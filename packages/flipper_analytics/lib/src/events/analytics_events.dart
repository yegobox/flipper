abstract final class AnalyticsEvents {
  /// Canonical "user was active" signal for PostHog DAU/WAU/retention dashboards.
  /// Emitted on cold start and each app foreground resume via [ProductActiveLifecycle].
  static const productActive = 'product_active';

  /// Someone opened or used a module (`module`: pos, books, hr, bar, hotel,
  /// flo, orders, kitchen, …; `action`: open, …). One event for every module,
  /// so adoption and retention per module come from one PostHog breakdown.
  static const featureUsed = 'feature_used';

  /// A settings search, once typing pauses (`surface`: desktop|phone,
  /// `query_length`, `result_count`). The query text is never sent.
  static const settingsSearch = 'settings_search';

  static const loginSuccess = 'login_success';
  static const loginFailed = 'login_failed';
  static const signupCompleted = 'signup_completed';
  static const transactionCompleted = 'transaction_completed';
  static const quickSellCompleted = 'quick_sell_completed';
  static const productCreated = 'product_created';
  static const productUpdated = 'product_updated';

  /// Whether a product/variant reached RRA (EBM), for a new product and for an
  /// edit. `rra_item_registered`: RRA accepted it. `rra_item_failed`: it did not
  /// (`stage`, `result_cd`, `result_msg`, `error_type`). `rra_item_skipped`: no
  /// RRA call was made (`reason`). All carry `operation` create|edit|resume.
  /// A failure also carries `trigger` (save|retry_60s|pay|after_sale|sweep)
  /// and `attempt`. `rra_item_resumed`: a half-registered item was finished
  /// later (`trigger`, `attempt`).
  static const rraItemRegistered = 'rra_item_registered';
  static const rraItemFailed = 'rra_item_failed';
  static const rraItemSkipped = 'rra_item_skipped';
  static const rraItemResumed = 'rra_item_resumed';
  static const businessSelected = 'business_selected';
  static const branchSelected = 'branch_selected';
  static const booksSessionStarted = 'books_session_started';
  static const dittoInitReady = 'ditto_init_ready';
  static const dittoInitFailed = 'ditto_init_failed';
  static const journalEntryPosted = 'journal_entry_posted';
  static const expenseRecorded = 'expense_recorded';
  static const bankStatementImported = 'bank_statement_imported';
}
