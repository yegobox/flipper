import 'dart:typed_data';

import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart'
    show delegationStoreProvider;
import 'package:flipper_dashboard/services/pdf_presentation_service.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/helpers/receipt_pdf_filename.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Lays out a finished receipt that was sent to be printed.
final sentReceiptPdfProvider =
    Provider<Future<Uint8List> Function(DelegationJob)>((ref) {
      final store = ref.watch(delegationStoreProvider);
      return (job) => pdfOfSentReceipt(
        job,
        store: store,
        capella: getIt<SyncStrategy>(
          instanceName: 'strategy',
        ).getStrategy(Strategy.capella),
      );
    });

/// Opens receipts in the computer's own PDF app, for when there is no printer
/// or it does not work. The receipt still counts as not printed.
class SentReceiptOpener {
  final _pdf = PdfPresentationService(saveDirectory: receiptsDirectory);

  /// Says itself what went wrong.
  Future<void> open(BuildContext context, WidgetRef ref, String jobId) {
    final store = ref.read(delegationStoreProvider);
    final layOut = ref.read(sentReceiptPdfProvider);
    String? customer;
    return _pdf.present(
      context,
      mode: PdfPresentationMode.open,
      build: () async {
        final job = await store.read(jobId);
        // Gone in the meantime; the message is the general one.
        if (job == null) throw const FormatException();
        customer = job.doc['customerName'] as String?;
        return layOut(job);
      },
      filename: () => buildReceiptPdfFilename(customerName: customer),
    );
  }
}
