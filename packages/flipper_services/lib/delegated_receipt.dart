import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/deferred_sale_receipt_persist.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/delegation_receiver.dart';
import 'package:flipper_services/payment_methods.dart';
import 'package:flipper_services/printers/unattended_receipt_printer.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:meta/meta.dart';
import 'package:uuid/uuid.dart';

/// The receiver this computer runs for the branch it is open on.
///
/// [notify] tells the people here a receipt came in. [mirror] saves the copy
/// of a finished job that is kept outside [store].
DelegationReceiver buildDelegationReceiver({
  required LocalStorage box,
  required dynamic capella,
  required DelegationJobStore store,
  required Future<void> Function(DelegationJob job, DelegationStep step) notify,
  required Future<void> Function(TransactionDelegation job) mirror,
  @visibleForTesting DelegatedReceiptWork? work,
}) {
  final printer = UnattendedReceiptPrinter(
    defaultPrinterName: () => box.readString(key: 'defaultPrinter'),
  );
  final told = <String>{};
  return DelegationReceiver(
    store: store,
    work:
        work ??
        TaxControllerReceiptWork(
          capella: capella,
          store: store,
          printUnattended: printer.print,
          printTestPage: printer.printTestPage,
        ),
    canServeBranch: (branchId) => branchId == box.getBranchId(),
    onFinished: (job, step) async {
      // Trouble is told once, however often it is tried again. Whoever sent a
      // test page is already watching for it.
      final tell = step == DelegationStep.printed
          ? !job.isTest
          : told.add(job.key);
      if (tell) unawaited(notify(job, step));
      if (job.isPrintOnly) return;
      await mirror(
        TransactionDelegation.fromJson(
          job.doc,
        ).copyWith(status: step.status, updatedAt: DateTime.now().toUtc()),
      );
    },
  );
}

/// The PDF of a finished receipt, on the computer that sent it or the one that
/// prints it. Changes nothing and never asks RRA.
Future<Uint8List> pdfOfSentReceipt(
  DelegationJob job, {
  required dynamic capella,
  required DelegationJobStore store,
  @visibleForTesting
  TaxController<ITransaction> Function(ITransaction)? controllerFor,
}) async {
  if (!job.hasPdf) {
    throw ArgumentError('Only a finished receipt has a PDF.');
  }
  Uint8List? pdf;
  await TaxControllerReceiptWork(
    capella: capella,
    store: store,
    printUnattended: (bytes) async => pdf = bytes,
    marksPrinted: false,
    controllerFor: controllerFor ?? TaxControllerReceiptWork._controller,
  ).print(job, job.signedReply);
  return pdf!;
}

/// Signs and prints another till's receipt through [TaxController], the way
/// this computer signs and prints its own.
///
/// The till that took the payment owns the sale. This one only adds what RRA
/// assigned to it, and a copy or refund never touches the original sale.
class TaxControllerReceiptWork implements DelegatedReceiptWork {
  TaxControllerReceiptWork({
    required this.capella,
    required this.store,
    required this.printUnattended,
    this.printTestPage,
    this.marksPrinted = true,
    this.controllerFor = _controller,
  });

  /// The Capella strategy.
  final dynamic capella;
  final DelegationJobStore store;

  /// Sends a receipt to this computer's printer, or throws.
  final Future<void> Function(Uint8List pdf) printUnattended;

  /// Prints a small page with these lines.
  final Future<void> Function(List<String> lines)? printTestPage;

  /// Whether the sale is marked as printed; not when it is only looked at.
  final bool marksPrinted;
  final TaxController<ITransaction> Function(ITransaction) controllerFor;

  static TaxController<ITransaction> _controller(ITransaction transaction) =>
      TaxController<ITransaction>(object: transaction);

  @override
  Future<Receipt?> sign(DelegationJob job, {required RraSigningWatch watch}) =>
      _signAndSave(job, watch: watch);

  @override
  Future<Receipt?> saveSigned(DelegationJob job, RwApiResponse reply) =>
      _signAndSave(job, alreadySigned: reply);

  Future<Receipt?> _signAndSave(
    DelegationJob job, {
    RraSigningWatch? watch,
    RwApiResponse? alreadySigned,
  }) => _forSender(job, () async {
    final sale = await _sale(job);
    final lines = await _lines(job);
    // Saved again later, it keeps the time RRA signed it.
    final now = alreadySigned == null
        ? DateTime.now()
        : job.signedAt?.toLocal() ?? DateTime.now();
    sale
      ..lastPaymentDate = now
      ..createdAt = now
      ..updatedAt = now;
    final purchaseCode = job.data['purchaseCode'] as String?;
    if (alreadySigned == null) await recoverSaleCustomerTinBeforeSigning(sale);
    final customer = await resolveCustomerForReceipt(
      transaction: sale,
      purchaseCode: purchaseCode,
    );
    final ownRow = printFailureFollowsSigning(job.receiptType);
    final rowId = ownRow ? receiptRowId(job) : null;
    final signed = await controllerFor(sale).generateRRAReceiptSignature(
      receiptType: job.receiptType,
      transaction: sale,
      purchaseCode: purchaseCode,
      salesSttsCd: job.data['salesSttsCd'] as String? ?? SalesSttsCd.approved,
      sarTyCd: job.data['sarTyCd'] as String?,
      originalInvoiceNumber: job.originalInvoiceNumber ?? sale.invoiceNumber,
      custMblNo: _customerPhone(sale)?.replaceAll(RegExp(r'\D'), ''),
      customerName: _customerName(sale),
      customer: customer,
      transactionItems: lines,
      // Recorded below, without the rest of this computer's older copy.
      persistReceiptTransactionFields: false,
      watch: watch,
      alreadySigned: alreadySigned,
      signedRowId: rowId,
    );
    if (signed.response.resultCd != '000') {
      throw Exception(signed.response.resultMsg);
    }
    if (!ownRow) await _recordOnSale(job, sale);
    return signed.presentationReceipt ?? await _storedReceipt(sale.id);
  });

  /// A copy's or refund's own row, the same each time this job is saved. A
  /// refund is signed once, so sending it again gives the same row too.
  static String receiptRowId(DelegationJob job) => const Uuid().v5(
    Namespace.url.value,
    DelegationJob.signedOnce(job.receiptType)
        ? 'delegated-receipt:${job.id}:${job.receiptType}'
        : 'delegated-receipt:${job.key}',
  );

  Future<void> _recordOnSale(DelegationJob job, ITransaction sale) async {
    await store.recordOnSale(
      transactionId: job.transactionId,
      branchId: job.branchId!,
      fields: {
        'receiptType': job.receiptType,
        'sarNo': sale.sarNo,
        'receiptNumber': sale.receiptNumber,
        'totalReceiptNumber': sale.totalReceiptNumber,
        'invoiceNumber': sale.invoiceNumber,
        'isProformaMode': job.receiptType == TransactionReceptType.PS,
        'isTrainingMode': job.receiptType == TransactionReceptType.TS,
        if (sale.purchaseCodeSkipped != null)
          'purchaseCodeSkipped': sale.purchaseCodeSkipped,
        'updatedAt': DateTime.now().toIso8601String(),
      },
    );
    // Older tills wait for this computer to complete the sale. Only a sale
    // still open is: a credit sale they parked stays parked.
    if (job.data['senderCompletesSale'] != true) {
      await capella.updateTransaction(
        transactionId: job.transactionId,
        status: COMPLETE,
        requireCurrentStatus: PENDING,
      );
    }
  }

  @override
  Future<void> print(
    DelegationJob job,
    RwApiResponse? reply, {
    Receipt? receipt,
  }) => _forSender(job, () async {
    if (job.isTest) {
      return printTestPage!([
        for (final line in job.data['page'] as List? ?? const []) '$line',
      ]);
    }
    final sale = await _sale(job);
    final lines = await _lines(job);
    final controller = controllerFor(sale);
    final ownRow = printFailureFollowsSigning(job.receiptType);
    // A print-only job says which row the sender signed it for.
    final rowId =
        (job.isPrintOnly ? job.receiptRowId : null) ??
        (ownRow ? receiptRowId(job) : sale.id);
    if (reply == null) {
      return _printPdf(
        await controller.buildNonFiscalReceiptPdfBytes(
          transaction: sale,
          transactionItems: lines,
          deferPresentation: true,
          markPrinted: false,
        ),
      );
    }
    final result = await controller.printReceipt(
      receiptType: job.receiptType,
      transaction: sale,
      salesSttsCd: job.data['salesSttsCd'] as String? ?? SalesSttsCd.approved,
      originalInvoiceNumber: job.originalInvoiceNumber ?? sale.invoiceNumber,
      customerName: _customerName(sale),
      transactionItems: lines,
      // Never signs, never opens a print dialog.
      presentationOnly: true,
      signedResponse: reply,
      deferPresentation: true,
      allowDelegationFallback: false,
      persistReceiptTransactionFields: false,
      presentationReceiptForPdf:
          receipt ??
          (job.isPrintOnly ? null : await _storedReceipt(rowId)) ??
          _receiptFromReply(job, controller, sale, reply, rowId),
    );
    await _printPdf(result.bytes);
    // The computer that signed it keeps the sale up to date itself.
    if (marksPrinted && !ownRow && !job.isPrintOnly) {
      try {
        await store.recordOnSale(
          transactionId: job.transactionId,
          branchId: job.branchId!,
          fields: {'receiptPrinted': true},
        );
      } catch (e, s) {
        // It is on paper; failing here would print it a second time.
        talker.error('[delegation] ${job.key} printed, not noted: $e', s);
      }
    }
  });

  Future<void> _printPdf(Uint8List? pdf) async {
    if (pdf == null) throw StateError('The receipt could not be laid out.');
    await printUnattended(pdf);
  }

  Future<Receipt?> _storedReceipt(String rowId) async =>
      await capella.getReceipt(transactionId: rowId) as Receipt?;

  /// The receipt, rebuilt from RRA's reply when saving it failed.
  Receipt _receiptFromReply(
    DelegationJob job,
    TaxController<ITransaction> controller,
    ITransaction sale,
    RwApiResponse reply,
    String rowId,
  ) {
    final signedAt = job.signedAt?.toLocal() ?? DateTime.now();
    final date =
        reply.data?.vsdcRcptPbctDate
            ?.toCompactDateTime()
            ?.toFormattedDateTime() ??
        '';
    return buildPresentationReceipt(
      receiptSignature: reply,
      transaction: sale,
      qrCode: controller.generateQRCode(
        date,
        reply,
        receiptType: job.receiptType,
        whenCreated: date,
      ),
      highestInvcNo: reply.usedInvcNo ?? 0,
      receiptNumber: '${reply.data?.rcptNo}/${reply.data?.totRcptNo}',
      whenCreated: signedAt,
      receiptType: job.receiptType,
    )..transactionId = rowId;
  }

  /// Runs [body] with the sending till's values and on its branch, also if
  /// someone here switches branch meanwhile.
  Future<T> _forSender<T>(DelegationJob job, Future<T> Function() body) =>
      TillFallbacks.runForJob(
        _tillFor(job),
        body,
        branchId: job.branchId,
        businessId: job.data['businessId'] as String?,
      );

  TillFallbacks _tillFor(DelegationJob job) {
    final till = job.senderTill;
    if (till.paymentTypeCode != null) return till;
    // Older tills do not send it; the tender's name is on the job.
    return TillFallbacks(
      paymentTypeCode: rraPaymentTypeCode(job.doc['paymentType'] as String?),
    );
  }

  static String _customerName(ITransaction sale) {
    // The sale's own, else what the sending till had, as when it signs itself.
    for (final name in [
      sale.customerName,
      TillFallbacks.current.customerName,
    ]) {
      if (name != null && name.trim().isNotEmpty) return name.trim();
    }
    return 'Walk-in Customer';
  }

  static String? _customerPhone(ITransaction sale) {
    final own = sale.customerPhone;
    return own != null && own.isNotEmpty
        ? own
        : TillFallbacks.current.customerPhone;
  }

  /// This computer's copy of the sale, else the one sent with the job, with
  /// the customer and amounts the sender signed for. Never saved as a whole.
  Future<ITransaction> _sale(DelegationJob job) async {
    final snapshot = job.data['transactionSnapshot'];
    Future<ITransaction?> sent() async => snapshot is Map
        ? await ITransactionDittoAdapter.instance.fromDittoDocument(
            Map<String, dynamic>.from(snapshot),
          )
        : null;
    // What is only printed says what the sender saw. This computer's copy may
    // be behind, on the cash received for one.
    var sale = job.isPrintOnly ? await sent() : null;
    if (sale == null) {
      final stored = await capella.transactions(id: job.transactionId) as List;
      sale = stored.isEmpty ? await sent() : stored.first as ITransaction;
    }
    if (sale == null) throw Exception('Transaction not found');

    final doc = job.doc;
    if ((doc['customerName'] as String? ?? '').isNotEmpty) {
      sale.customerName = doc['customerName'] as String;
    }
    sale
      ..customerTin = doc['customerTin'] as String? ?? sale.customerTin
      ..customerBhfId = doc['customerBhfId'] as String? ?? sale.customerBhfId
      ..paymentType = doc['paymentType'] as String? ?? sale.paymentType;
    if (printFailureFollowsSigning(job.receiptType)) {
      // Not here yet when the job arrives before the sale does.
      sale.invoiceNumber ??= job.originalInvoiceNumber;
    }
    final subTotal = (doc['subTotal'] as num?)?.toDouble() ?? 0;
    if (subTotal > 0) sale.subTotal = subTotal;
    if (snapshot is Map) {
      final phone = '${snapshot['customerPhone'] ?? ''}';
      if (phone.isNotEmpty) sale.customerPhone = phone;
      sale
        ..sarTyCd = snapshot['sarTyCd']?.toString() ?? sale.sarTyCd
        ..taxAmount =
            (snapshot['taxAmount'] as num?)?.toDouble() ?? sale.taxAmount;
    }
    return sale;
  }

  /// The lines sent with the job; the stores are only for older jobs.
  Future<List<TransactionItem>> _lines(DelegationJob job) async {
    final snapshots = job.data['itemSnapshots'];
    if (snapshots is List && snapshots.isNotEmpty) {
      final lines =
          capella.transactionItemsFromDelegationSnapshots(snapshots)
              as List<TransactionItem>;
      if (lines.isNotEmpty) return lines;
    }
    final ids = [for (final id in job.data['items'] as List? ?? []) '$id'];
    if (ids.isNotEmpty) {
      final lines =
          await capella.transactionItems(itemIds: ids) as List<TransactionItem>;
      if (lines.isNotEmpty) return lines;
    }
    final lines =
        await capella.transactionItems(transactionId: job.transactionId)
            as List<TransactionItem>;
    if (lines.isNotEmpty) return lines;
    throw Exception(
      'Missing line items in delegation payload. Re-send the sale from the '
      'POS device (delegation must include item snapshots).',
    );
  }
}
