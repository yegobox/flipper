import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:convert';

import 'package:flipper_models/flipper_http_client.dart';
import 'package:flipper_models/helperModels/pin.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/social_token.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/interfaces/DelegationInterface.dart';
import 'package:flipper_models/sync/interfaces/auth_interface.dart';
import 'package:flipper_models/sync/interfaces/branch_interface.dart';
import 'package:flipper_models/sync/interfaces/business_interface.dart';
import 'package:flipper_models/sync/interfaces/category_interface.dart';
import 'package:flipper_models/sync/interfaces/conversation_interface.dart';
import 'package:flipper_models/sync/interfaces/counter_interface.dart';
import 'package:flipper_models/sync/interfaces/customer_interface.dart';
import 'package:flipper_models/sync/interfaces/delete_interface.dart';
import 'package:flipper_models/sync/interfaces/ebm_interface.dart';
import 'package:flipper_models/sync/interfaces/product_interface.dart';
import 'package:flipper_models/sync/interfaces/receipt_interface.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/interfaces/stock_recount_interface.dart';
import 'package:flipper_models/sync/mixins/shift_mixin.dart';
import 'package:flipper_services/constants.dart';
import 'package:http/http.dart' as http;
import 'package:flipper_models/sync/interfaces/purchase_interface.dart';
import 'package:flipper_models/sync/interfaces/tenant_interface.dart';
import 'package:flipper_models/sync/interfaces/transaction_interface.dart';
import 'package:flipper_models/sync/interfaces/transaction_item_interface.dart';
import 'package:flipper_models/sync/interfaces/variant_interface.dart';
import 'package:flipper_models/sync/mixins/asset_mixin.dart';
import 'package:flipper_models/sync/interfaces/log_interface.dart';
import 'package:supabase_models/brick/models/credit.model.dart';
import 'package:flipper_services/ai_strategy.dart';
// import 'package:flipper_models/helperModels/iuser.dart';
import 'package:flipper_models/sync/interfaces/personal_goals_interface.dart';
import 'package:flipper_models/sync/interfaces/bar_interface.dart';
import 'package:flipper_models/sync/interfaces/hotel_interface.dart';
import 'package:flipper_models/sync/interfaces/production_output_interface.dart';
import 'package:flipper_models/sync/interfaces/getter_operations_interface.dart';
import 'package:flipper_models/helperModels/iuser.dart';

// import 'package:flipper_services/database_provider.dart'
//     if (dart.library.html) 'package:flipper_services/DatabaseProvider.dart';

enum ClearData { Business, Branch }

abstract class DataMigratorToLocal {
  Future<DataMigratorToLocal> configure({
    required bool useInMemoryDb,
    bool useFallBack = false,
    String? encryptionKey,
    String? businessId,
    String? branchId,
    int? userId,
  });

  DataMigratorToLocal instance();
  void copyRemoteDataToLocalDb();
  List<String> activeRealmSubscriptions();
}

abstract class DatabaseSyncInterface extends AiStrategy
    implements
        BranchInterface,
        PurchaseInterface,
        BusinessInterface,
        VariantInterface,
        AuthInterface,
        TransactionItemInterface,
        TransactionInterface,
        HttpClientInterface,
        ProductInterface,
        TenantInterface,
        DeleteInterface,
        EbmInterface,
        AssetInterface,
        CustomerInterface,
        CategoryInterface,
        StockRecountInterface,
        ShiftApi,
        StockInterface,
        CounterInterface,
        DelegationInterface,
        ConversationInterface,
        ReceiptInterface,
        ProductionOutputInterface,
        PersonalGoalsInterface,
        BarInterface,
        HotelInterface,
        LogInterface,
        GetterOperationsInterface {
  // Repository get repository;
  // DatabaseProvider? capella;
  // AsyncCollection? branchCollection;
  // AsyncCollection? businessCollection;
  // AsyncCollection? accessCollection;
  // AsyncCollection? permissionCollection;
  Future<List<Product>> products({required String branchId});
  Future<void> startReplicator();

  Future<void> initCollections();

  Future<SocialToken?> loginOnSocial({
    String? phoneNumberOrEmail,
    String? password,
  });

  Future<List<Configurations>> taxes({required String branchId});
  Future<Configurations> saveTax({
    required String configId,
    required double taxPercentage,
  });

  Future<double> totalStock({String? productId, String? variantId});

  Stream<List<Product>> productStreams({String? prodIndex});

  Future<List<PColor>> colors({required String branchId});
  Future<List<IUnit>> units({required String branchId});
  FutureOr<T?> create<T>({required T data});

  /// Upserts [device] keyed strictly by its own id, bypassing the
  /// userId-based device-linking dedup used by [create]. Needed so distinct
  /// physical machines that happen to share a login (e.g. multiple desktop
  /// stations under one account) still get their own Device row.
  Future<Device> upsertDevice(Device device);
  Future<http.StreamedResponse> send(http.BaseRequest request);
  Future<http.Response> get(Uri url, {Map<String, String>? headers});
  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> patch(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> put(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> getUniversalProducts(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Stream<double> wholeStockValue({required String branchId});

  Future<PColor?> getColor({required String id});

  FutureOr<Configurations?> getByTaxType({required String taxtype});

  FutureOr<void> addAccess({
    required String userId,
    required String featureName,
    required String accessLevel,
    required String userType,
    required String status,
    required String branchId,
    required String businessId,
    DateTime? createdAt,
  });
  Future<int> addUnits<T>({required List<Map<String, dynamic>> units});

  Future<int> addFavorite({required Favorite data});

  Future<List<Favorite>> getFavorites();
  Future<Favorite?> getFavoriteById({required String favId});
  Future<Favorite?> getFavoriteByProdId({required String prodId});
  Future<Favorite?> getFavoriteByIndex({required String favIndex});
  Stream<Favorite?> getFavoriteByIndexStream({required String favIndex});
  Stream<Tenant?> getDefaultTenant({required String businessId});
  Future<int> deleteFavoriteByIndex({required String favIndex});

  // AI Conversation History Methods
  Future<List<Message>> getConversationHistory({
    required String conversationId,
    DateTime? startDate,
    DateTime? endDate,
    int? limit,
    int? offset,
  });

  Stream<List<Message>> conversationStream({required String conversationId});

  Future<Variant?> getCustomVariant({
    required String businessId,
    required String branchId,
    required int tinNumber,
    required String bhFId,
  });

  Future<Variant?> getUtilityVariant({
    required String name,
    required String branchId,
  });

  Future<ITransaction> collectPayment({
    required double cashReceived,
    ITransaction? transaction,
    required String paymentType,
    required double discount,
    required String branchId,
    required String bhfId,
    required bool isProformaMode,
    required bool isTrainingMode,
    required String transactionType,
    String? categoryId,
    bool directlyHandleReceipt = false,
    required bool isIncome,
    String? customerName,
    String? customerTin,
    String? customerPhone,
    required String countryCode,
    String? note,

    /// When set (e.g. [COMPLETE]), written in the same transaction update as payment fields.
    String? completionStatus,

    /// Status to use for personal-goal/shift financial-sweep eligibility when
    /// it must differ from the persisted [completionStatus] (Ticket Review +
    /// Handover workflow). Defaults to [completionStatus] when omitted.
    String? financialCompletionStatus,

    /// When set, skip loading line items from the local DB (faster for cash book after a fresh insert).
    List<TransactionItem>? preloadedLineItems,

    /// Set by [completeCashMovement] so auto-allocation uses cash amount, not SKU margin.
    bool isUtilityCashbookMovement = false,

    /// When true, skips auto-allocation (e.g. manual goal cash-in intent on the same save).
    bool skipPersonalGoalAutoSweep = false,

    /// When true, mutates [transaction] in memory (shift totals, cash fields) but does not
    /// persist the transaction row; caller must persist (e.g. one [updateTransaction] on completion).
    bool skipTransactionPersist = false,

    /// When true with [skipTransactionPersist], only runs shift / goal side effects;
    /// [cashReceived] must already be set on [transaction] (Quick Selling hot path).
    bool skipCashMutation = false,

    /// False when no money crosses the drawer, so the open shift's expected
    /// cash must not move (a booking advance applied to a hotel folio).
    bool updateShift = true,
  });

  /// Cash book fast path: one pending txn, one utility line, then completion.
  ///
  /// [utilityVariantName] is typically [TransactionType.cashIn] or [TransactionType.cashOut].
  /// [transactionTypeForRecord] is the category/reporting label (see cashbook / keypad).
  /// [skipPersonalGoalAutoSweep]: when true, skips Capella auto-allocation into goals
  /// (e.g. cashbook opened from a goal so the full amount is credited manually).
  Future<ITransaction> completeCashMovement({
    required String branchId,
    required String bhfId,
    required double cashReceived,
    required bool isIncome,
    required String utilityVariantName,
    required String paymentType,
    required double discount,
    required String countryCode,
    required bool isProformaMode,
    required bool isTrainingMode,
    required String transactionTypeForRecord,
    String? categoryId,
    String? note,
    bool skipPersonalGoalAutoSweep = false,

    /// When the money actually moved, for a movement recorded after the fact
    /// (a bank SMS confirmed from the Cash Book review queue). Null means now.
    DateTime? occurredAt,

    /// See [collectPayment]'s `updateShift`.
    bool updateShift = true,
  });

  Future<Setting?> getSetting({required String businessId});

  /// Links [customer] to [transaction]. [includeTin] false leaves the sale's
  /// `customerTin` as it is: used once RRA has signed the sale, so a TIN the
  /// receipt never carried can't make its refund or copy ask for a purchase
  /// code.
  FutureOr<void> assignCustomerToTransaction({
    required Customer customer,
    required ITransaction transaction,
    bool includeTin = true,
  });
  FutureOr<void> removeCustomerFromTransaction({
    required ITransaction transaction,
  });
  Stream<List<Customer>> customersStream({
    required String branchId,
    String? key,
    String? id,
  });

  Future<int> deleteTransactionByIndex({required String transactionIndex});

  Future<int> sendReport({required List<TransactionItem> transactionItems});

  Future<void> saveDiscount({
    required String branchId,
    required name,
    double? amount,
  });

  Future<int> userNameAvailable({
    required String name,
    required HttpClientInterface flipperHttpClient,
  });

  bool isSubscribed({required String feature, required String businessId});

  Future<List<Product>> productsFuture({required String branchId});

  FutureOr<List<Stock>> stocks({required String branchId});
  Future<Stock?> getStockById({required String id});

  Future<Variant?> getVariant({
    String? id,
    String? modrId,
    String? name,
    String? bcd,
    String? stockId,
    String? taskCd,
    String? itemClsCd,
    String? itemNm,
    String? itemCd,
    String? productId,

    /// When true (bulk import), wait for Capella/Ditto sync after a local miss.
    /// Interactive POS/checkout must leave this false to avoid multi-second stalls.
    bool fetchRemote = false,
  });
  Future<bool> isTaxEnabled({
    required String businessId,
    required String branchId,
  });

  Future<Receipt?> getReceipt({required String transactionId});

  Future<void> refund({required int itemId});
  // Variant? getVariantByProductId({required String productId});

  Future<int> size<T>({required T object});
  Future<Counter?> getCounter({
    required String branchId,
    required String receiptType,
    required bool fetchRemote,
  });
  Future<String?> getPlatformDeviceId();

  Future<bool> bindProduct({
    required String productId,
    required String tenantId,
  });
  Future<Product?> findProductByTenantId({required String tenantId});

  // Future<void> deleteAllProducts();

  Future<void> patchSettings({required Setting setting});

  Future<Device?> getDevice({
    required String phone,
    required String linkingCode,
  });
  Future<Device?> getDeviceById({required int id});
  Future<List<Device>> getDevices({required String businessId});
  Future<void> loadConversations({
    required String businessId,
    int? pageSize = 10,
    String? pk,
    String? sk,
  });

  Stream<List<Variant>> geVariantStreamByProductId({required String productId});

  FutureOr<({double income, double expense})> getTransactionsAmountsSum({
    required String period,
  });

  Stream<Tenant?> authState({required String branchId});

  /// [localOnly]: only this device's cache, never the network (null on a
  /// miss). The PIN step uses it so a new device asks for the code first.
  Future<IPin?> getPin({
    required String pinString,
    required HttpClientInterface flipperHttpClient,
    bool localOnly = false,
  });
  FutureOr<Pin?> getPinLocal({
    String? userId,
    String? phoneNumber,
    required bool alwaysHydrate,
  });
  Future<void> configureSystem(
    String userPhone,
    IUser user, {
    required bool offlineLogin,
  });
  Future<Pin?> savePin({required Pin pin});

  Stream<double> totalSales({required String branchId});

  /// Deletes `public/branch-<branchId>/<fileName>` from R2. False = retry later.
  Future<bool> removeStoredFile({required String fileName});
  Future<List<Product>> getProducts({
    String? key,
    int? prodIndex,
    required String branchId,
  });

  Future<void> saveComposite({required Composite composite});
  FutureOr<List<Composite>> composites({
    String? productId,
    String? variantId,
    bool localOnly = false,
  });
  Future<String> uploadReceiptPdf(
    Uint8List pdfData,
    String fileName, {
    required String transactionId,
  });

  /// Old name of [uploadReceiptPdf], still called by the pinned `receipt`
  /// submodule (`SaveFile.dart`). Remove once that submodule is bumped.
  @Deprecated('Use uploadReceiptPdf')
  Future<String> uploadPdfToS3(
    Uint8List pdfData,
    String fileName, {
    required String transactionId,
  }) => uploadReceiptPdf(pdfData, fileName, transactionId: transactionId);
  DatabaseSyncInterface instance();
  Stream<List<Report>> reports({required String branchId});
  Stream<List<DailyReportFile>> dailyReportFilesStream({
    required String branchId,
  });
  Future<int> archiveDailyReportFiles({
    required String branchId,
    required List<DailyReportFile> files,
    String? dataConnectorUrl,
  });
  Future<void> refreshDailyReportFilesFromCloud({required String branchId});
  Report report({required int id});

  FutureOr<bool> isAdmin({required String userId, required String appFeature});
  Future<List<Access>> access({
    required String userId,
    String? featureName,
    required bool fetchRemote,
  });
  Future<List<Access>> allAccess({required String userId});
  Stream<List<InventoryRequest>> requestsStream({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  });
  FutureOr<Tenant?> getTenant({String? userId, int? pin});

  Future<({String url, int userId, String customerCode})> subscribe({
    required String businessId,
    required Business business,
    required int agentCode,
    required HttpClientInterface flipperHttpClient,
    required int amount,
  });

  Future<bool> firebaseLogin({String? token});
  FutureOr<Plan?> saveOrUpdatePaymentPlan({
    required String businessId,
    List<String>? addons,
    required String selectedPlan,
    String? planTemplateId,
    required int additionalDevices,
    required bool isYearlyPlan,

    /// `daily` | `monthly` | `yearly`. Null keeps the older
    /// monthly-or-yearly behaviour, which cannot express a daily plan.
    String? rule,
    required double totalPrice,
    // required String payStackUserId,
    required String paymentMethod,
    String? customerCode,
    Plan? plan,
    int numberOfPayments = 1,
    required HttpClientInterface flipperHttpClient,
  });
  Future<Plan?> getPaymentPlan({
    required String businessId,
    bool? fetchOnline,
    bool? preferFresh,
  });
  Future<SubscriptionPlanCatalog> getSubscriptionPlanCatalog();
  Future<void> upsertPlan({
    required String businessId,
    required Plan selectedPlan,
  });

  // Discount code methods
  Future<Map<String, dynamic>> validateDiscountCode({
    required String code,
    required String planName,
    required double amount,
  });

  Future<String?> applyDiscountToPlan({
    required String planId,
    required String discountCodeId,
    required double originalPrice,
    required double discountAmount,
    required double finalPrice,
    required String businessId,
  });

  Future<Map<String, dynamic>?> getPlanDiscount({required String planId});

  double calculateDiscount({
    required double originalPrice,
    required String discountType,
    required double discountValue,
  });

  Future<void> cleanDuplicatePlans();
  FutureOr<FlipperSaleCompaign?> getLatestCompaign();

  Future<void> deleteItemFromCart({
    required TransactionItem transactionItemId,
    String? transactionId,
  });

  Future<void> createOrUpdateBranchOnCloud({
    required Branch branch,
    required bool isOnline,
  });

  Future<void> refreshSession({required String branchId, int? refreshRate = 5});
  Future<String> createStockRequest(
    List<TransactionItem> items, {
    required String mainBranchId,
    required String subBranchId,
    String? deliveryNote,
    String? orderNote,
    String? financingId,
    String? requestId,
    String? mainBranchName,
    String? subBranchName,
  });

  Future<Business?> signup({
    required Map business,
    required HttpClientInterface flipperHttpClient,
  });
  Future<Business?> getBusiness({String? businessId});
  Future<Business?> defaultBusiness();
  FutureOr<Branch?> defaultBranch();

  Future<List<Business>> getContacts();

  Future<List<UnversalProduct>> universalProductNames({
    required String branchId,
  });

  Future<void> deleteBranch({
    required String branchId,
    required HttpClientInterface flipperHttpClient,
  });

  /// [payerName] is the optional name on the MoMo/bank account that tendered
  /// this line, for the common case where the payer is not the customer
  /// attached to the transaction. Blank/whitespace is stored as null. Ignored
  /// when [paymentRecord] is supplied (that record already carries its own).
  FutureOr<void> savePaymentType({
    TransactionPaymentRecord? paymentRecord,
    String? transactionId,
    double amount = 0.0,
    String? paymentMethod,
    String? payerName,
    required bool singlePaymentOnly,
    bool saleCompletionFastPath = false,
  });

  SendPort? sendPort;
  ReceivePort? receivePort;
  Future<String> getFirebaseToken();

  Future<void> sendMessageToIsolate({Map<String, dynamic>? message});
  Future<void> spawnIsolate(dynamic isolateHandler);

  Future<void> processItem({
    required Variant item,
    required Map<String, String> quantitis,
    required Map<String, String> taxTypes,
    required Map<String, String> itemClasses,
    required Map<String, String> itemTypes,
  });

  Future<void> updateCounters({
    required List<Counter> counters,
    RwApiResponse? receiptSignature,
    int? consumedInvcNo,
  });

  FutureOr<void> updateCategory({
    required String categoryId,
    String? name,
    bool? active,
    bool? focused,
    String? branchId,
    String? skuPrefix,
  });

  FutureOr<void> updateUnit({
    required String unitId,
    String? name,
    bool? active,
    String? branchId,
  });

  FutureOr<void> updateColor({
    required String colorId,
    String? name,
    bool? active,
  });

  FutureOr<void> updateReport({required String reportId, bool? downloaded});

  FutureOr<void> updateNotification({
    required String notificationId,
    bool? completed,
  });

  FutureOr<void> updateStockRequest({
    required String stockRequestId,
    DateTime? updatedAt,
    String? status,
    String? approvedBy,
    DateTime? approvedAt,
    String? deliveryNote,
    String? orderNote,
  });

  FutureOr<void> updateAcess({
    required String userId,
    String? featureName,
    String? status,
    String? accessLevel,
    String? userType,
  });
  FutureOr<void> updateAsset({required String assetId, String? assetName});

  FutureOr<void> updatePin({
    required String userId,
    String? phoneNumber,
    String? tokenUid,
  });

  FutureOr<void> deleteAll<T extends Object>({required String tableName});

  FutureOr<void> addCategory({
    required String name,
    required String branchId,
    required bool active,
    required bool focused,
    required DateTime lastTouched,
    String? id,
    required DateTime createdAt,
    required deletedAt,
  });

  FutureOr<void> addColor({required String name, required String branchId});

  void whoAmI();

  FutureOr<LPermission?> permission({required String userId});

  void updateAccess({
    required String accessId,
    required String userId,
    required String featureName,
    required String accessLevel,
    required String status,
    required String branchId,
    required String businessId,
    required String userType,
  }) {}

  FutureOr<List<LPermission>> permissions({required String userId});

  void notify({required AppNotification notification}) {}

  conversations({int? conversationId}) {}

  getTop5RecentConversations() {}

  Future<void> createNewStock({
    required Variant variant,
    required TransactionItem item,
    required String subBranchId,
  });

  FutureOr<bool> isBranchEnableForPayment({
    required String currentBranchId,
    bool fetchRemote = false,
  });
  FutureOr<void> setBranchPaymentStatus({
    required String currentBranchId,
    required bool status,
  });

  /// Upserts a CustomerPayment. If a payment with the same ID already exists,
  /// it will be updated, otherwise a new payment will be created.
  Future<CustomerPayments> upsertPayment(CustomerPayments payment);

  Future<CustomerPayments?> getPayment({required String paymentReference});
  Future<Credit?> getCredit({required String branchId});
  Stream<Credit?> credit({required String branchId});
  Future<void> updateCredit(Credit credit);

  /// Fetches a CustomerPayment by its ID.
  Future<CustomerPayments?> getPaymentById(String id);

  /// Fetches all CustomerPayments.
  Future<List<CustomerPayments>> getAllPayments();

  /// Deletes a CustomerPayment by its ID
  Future<void> deletePaymentById(String id);

  Future<List<Country>> countries();

  Future<double> fetchProfit(String branchId);

  Future<double> fetchCost(String branchId);
  Future<List<BusinessAnalytic>> analytics({required String branchId});
  Stream<List<BusinessAnalytic>> streamRemoteAnalytics({
    required String branchId,
  });
  Future<void> deleteFailedQueue();
  Future<int> queueLength();

  Future<List<FinanceProvider>> financeProviders();
  Future<VariantBranch?> variantBranch({
    required String variantId,
    required String destinationBranchId,
  });

  Future<BusinessInfo> initializeEbm({
    required String tin,
    required String bhfId,
    required String dvcSrlNo,
  });

  /// Transfers assigned to [driverUserId] as driver, from any branch.
  Stream<List<InventoryRequest>> requestsStreamForDriver({
    required String driverUserId,
    int limit = 50,
  });

  /// One request, live (null while it is not on this device).
  Stream<InventoryRequest?> requestStream({required String requestId});

  /// Writes [fields] onto the `stock_requests` document [requestId] as-is
  /// (top-level fields only). Each branch writes only its own transfer fields.
  Future<void> updateStockRequestFields({
    required String requestId,
    required Map<String, dynamic> fields,
  });

  /// Recent requests where [branchId] is the sender or the requester.
  Future<List<InventoryRequest>> stockRequestsForBranch({
    required String branchId,
    int limit = 200,
  });

  Future<void> updateStockRequestItem({
    required String requestId,
    required String transactionItemId,
    int? quantityApproved,

    /// Added to the stored quantityApproved, read inside the same
    /// read-modify-write, so a second approval never overwrites the first.
    int? addQuantityApproved,
    int? quantityRequested,
    bool? ignoreForReport,
  });
}
