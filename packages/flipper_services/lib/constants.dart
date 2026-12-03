import 'package:flutter/material.dart';
import 'package:universal_platform/universal_platform.dart';
import 'package:google_fonts/google_fonts.dart';

// Constants
const String PAYMENT_UPDATE_REQUIRED =
    "Please update the payment as payment has failed";
const String PAYMENT_REACTIVATION_REQUIRED =
    "Payment failed. Please re-activate your payment method";

const int dbVersion = 46;

/// Written when a launcher shortcut opens the app before the dashboard shell is ready;
/// cleared after navigation from quick access / shortcuts.
const String kPendingLauncherShortcutPageKey = 'pending_launcher_shortcut_page';

/// Inner dashboard tab (e.g. `delegations`) requested from a notification tap.
const String kPendingDashboardPageKey = 'pending_dashboard_page';

// Enums
enum FilterType { CUSTOMER, TRANSACTION, NS, CS, NR, TS, PS, CR, CP, PR, TR }

class TransactionReceptType {
  static const NS = "NS";
  static const NR = "NR";
  static const CS = "CS";
  static const TS = "TS";
  static const PS = "PS";
  static const CR = "CR";
  static const TR = "TR";
}

class StockInOutType {
  // Incoming Types
  static const String import = "01"; // Incoming-Import
  static const String purchase = "02"; // Incoming-Purchase
  static const String returnIn = "03"; // Incoming-Return
  static const String stockMovementIn = "04"; // Incoming-Stock Movement
  static const String processingIn = "05"; // Incoming-Processing
  static const String adjustmentIn = "06"; // Incoming-Adjustment

  // Outgoing Types
  static const String sale = "11"; // Outgoing-Sale
  static const String returnOut = "12"; // Outgoing-Return
  static const String stockMovementOut = "13"; // Outgoing-Stock Movement
  static const String processingOut = "14"; // Outgoing-Processing
  static const String discarding = "15"; // Outgoing-Discarding
  static const String adjustmentOut =
      "16"; // Outgoing-Adjustment, this can be used when marking if item is damaged etc...
}

class SalesSttsCd {
  static const String waitingForApproval = "01";
  static const String approved = "02";
  static const String voided = "03";
  static const String cancelled = "04";
  static const String refunded = "05";
  static const String transferred = "06";
}

// Classes
class RequestStatus {
  static const String pending = 'pending';
  static const String processing = 'processing';
  static const String approved = 'approved';
  static const String partiallyApproved = 'partiallyApproved';
  static const String rejected = 'rejected';
  static const String fulfilled = 'fulfilled';

  static const voided = 'voided';

  /// Display and filter value only, never stored: sent but not yet fully
  /// received (see `transferDisplayStatus`).
  static const String inTransit = 'inTransit';
}

/// Modules shown in User Management permission matrix (no "Custom Amount" — legacy product only).
final features = [
  AppFeature.Inventory,
  AppFeature.Settings,
  AppFeature.Reports,
  AppFeature.Transactions,
  AppFeature.Tickets,
  AppFeature.Orders,
  AppFeature.Leads,
  AppFeature.AddProduct,
  AppFeature.Sales,
  AppFeature.Driver,
  AppFeature.Stock,
  AppFeature.ShiftHistory,
  AppFeature.TicketReview,
  AppFeature.StockHandover,
  AppFeature.HideStockQuantity,
  AppFeature.BarMode,
  AppFeature.HotelMode,
  AppFeature.Books,
  AppFeature.Flo,
  AppFeature.HR,
];

class AppFeature {
  static const String Sales = "Sales";
  static const String Inventory = "Inventory";
  static const String Reports = "Reports";
  static const String Settings = "Settings";
  static const String ShiftHistory = "ShiftHistory";
  static const String Tickets = "Tickets";
  static const String Leads = "Leads";
  static const String AddProduct = "Add Product";
  static const String Orders = "Orders";

  /// Read-only transaction history view (grantable at `read` for view-only
  /// staff). Its one mutation — refund — is gated on write/admin.
  static const String Transactions = "Transactions";
  static const String CustomAmount = "Custom Amount";
  static const String Driver = "Driver";
  static const String Stock = "Stock";

  /// Agent commission-only login; not shown in User Management permission matrix.
  static const String Commission = "Commission";

  /// Ticket Review + Handover workflow: confirm declared payment landed in the
  /// right channel before a paid ticket can proceed to handover.
  static const String TicketReview = "TicketReview";

  /// Ticket Review + Handover workflow: confirm an item physically left stock.
  static const String StockHandover = "StockHandover";

  /// Opt-in privacy control (grant-to-hide): when a user HAS this grant, stock
  /// quantities ("N in stock") are hidden from them across the POS/catalog.
  /// Absence of the grant (the default) shows quantities as before.
  static const String HideStockQuantity = "Hide Stock Quantity";

  /// Bar Mode tables + tabs. Grantable on its own, without [Sales]: a waiter
  /// granted only this never reaches the plain POS. Until someone in the
  /// business holds it, Bar Mode stays open to every staff member.
  static const String BarMode = "Bar Mode";

  /// Hotel Mode front desk (rooms, stays, folios). Same rules as [BarMode].
  static const String HotelMode = "Hotel Mode";

  /// Flipper Books (accounting). Until someone in the business holds it,
  /// Books stays open to every staff member, as before it was grantable.
  static const String Books = "Books";

  /// Flo, the AI assistant. Same rollout rule as [Books].
  static const String Flo = "Flo";

  /// Flipper HR (people, leave, payroll). Only an Admin-level grant opens it,
  /// since HR's own RLS honours nothing less (`canRunHr`).
  static const String HR = "HR";
}

class AccessLevel {
  static const String WRITE = "write";
  static const String ADMIN = "admin";
  static const String READ = "read";
}

class UserType {
  static const String ADMIN = "Admin";
  static const String CASHIER = "Cashier";
}

class AppActions {
  static const String updated = "updated";
  static const String synchronized = "synchronized";
  static const String deleted = "deleted";
  static const String created = "created";
  static const String defaultCategory = "default";
  static const String remote = "remote";
}

class TransactionType {
  static const String cashIn = 'Cash In';
  static const String cashOut = 'Cash Out';
  static const String sale = 'Sale';
  static const String purchase = 'Purchase';
  static const String adjustment = 'adjustment';
  static const String importation = 'Import';
  static const String salary = 'Salary';
  static const String transport = 'Transport';
  static const String airtime = 'Airtime';
  static const List<String> acceptedCashOuts = [salary, transport, airtime];
}

class TransactionPeriod {
  static String today = 'Today';
  static String thisWeek = 'This Week';
  static String thisMonth = 'This Month';
}

class NavigationPurpose {
  static String home = 'Home';
  static String back = 'Back';
}

// Lists
const List<String> paymentTypes = [
  'CASH',
  'CREDIT',
  'CASH/CREDIT',
  'BANK CHECK',
  'DEBIT&CREDIT CARD',
  'MOBILE MONEY',
  'AIRTEL MONEY',
  'OTHER',
];

List<String> accessLevels = ['No Access', 'read', 'write', 'admin'];

// Functions
void showSnackBar(
  BuildContext context,
  String message, {
  required Color textColor,
  required Color backgroundColor,
}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      width: 400,
      behavior: SnackBarBehavior.floating,
      backgroundColor: backgroundColor,
      content: Text(
        message,
        style: GoogleFonts.poppins(
          fontWeight: FontWeight.w400,
          fontSize: 20,
          color: textColor,
        ),
      ),
    ),
  );
}

// Variables
// String EBMURL = "http://localhost:8080/rra";
// String EBMURL = "https://turbo.yegobox.com/rra";

const String defaultApp = 'defaultApp';
const String PARKED = 'parked';
const String WAITING = 'waiting';
const String PENDING = 'pending';
const String PROCESSING = 'processing';
const String WAITING_MOMO_COMPLETE = 'waitingMomoComplete';
const String BARCODE = 'BARCODE';
const String CUSTOM_PRODUCT = "Custom Amount";
const String TEMP_PRODUCT = "temp";
const String COLOR = "#e74c3c";
const String ATTENDANCE = 'attendance';
const String LOGIN = 'login';
const String SELLING = 'selling';
const String SALE = 'Sale';
const String ORDERING = 'ordering';
const String IN_PROGRESS = 'inProgress';
const String COMPLETE = 'completed';

/// Ticket Review + Handover workflow (opt-in per business via
/// `Setting.enableTicketReviewWorkflow`). A fully-paid ticket lands here
/// instead of [COMPLETE] so it stays visible in the Review Queue.
const String PENDING_REVIEW = 'pendingReview';

/// Reviewed, awaiting stock-manager handover confirmation. Visible again in
/// the normal Tickets list until handover is recorded, at which point the
/// ticket becomes [COMPLETE] exactly like today.
const String AWAITING_HANDOVER = 'awaitingHandover';

const List<Color> colors = [
  Colors.red,
  Colors.pink,
  Colors.purple,
  Colors.deepPurple,
  Colors.indigo,
  Colors.blue,
  Colors.lightBlue,
  Colors.cyan,
  Colors.teal,
  Colors.green,
  Colors.lightGreen,
  Colors.lime,
  Colors.yellow,
  Colors.amber,
  Colors.orange,
  Colors.deepOrange,
  Colors.brown,
  Colors.grey,
  Colors.blueGrey,
  Colors.black,
];

const Color primary = Color(0xFF399df8);
bool isMacOs = UniversalPlatform.isMacOS;
bool isIos = UniversalPlatform.isIOS;
bool isAndroid = UniversalPlatform.isAndroid;
bool isWeb = UniversalPlatform.isWeb;
bool isWindows = UniversalPlatform.isWindows;
bool isLinux = UniversalPlatform.isLinux;
bool isDesktopOrWeb = UniversalPlatform.isDesktopOrWeb;

/// No VSDC runs on this device, so RRA calls go to the branch's remote VSDC
/// (`Ebm.remoteServerUrl`) where one is set: phones, and the web POS — a
/// browser cannot reach a till's local VSDC either.
bool get vsdcIsRemote => isWeb || isAndroid || isIos;

/// [remoteServerUrl] when [useRemote] and it is set, else [taxServerUrl].
String? pickTaxServerUrl(
  String? taxServerUrl,
  String? remoteServerUrl, {
  required bool useRemote,
}) {
  final remote = remoteServerUrl?.trim() ?? '';
  return useRemote && remote.isNotEmpty ? remote : taxServerUrl;
}

// Styles
ButtonStyle primaryButtonStyle = ButtonStyle(
  shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
    (states) =>
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
  ),
  backgroundColor: WidgetStateProperty.all<Color>(Color(0xff006AFE)),
  overlayColor: WidgetStateProperty.resolveWith<Color?>((
    Set<WidgetState> states,
  ) {
    if (states.contains(WidgetState.hovered)) {
      return Color(0xff006AFE);
    }
    if (states.contains(WidgetState.focused) ||
        states.contains(WidgetState.pressed)) {
      return Color(0xff006AFE);
    }
    return null;
  }),
);

ButtonStyle secondaryButtonStyle = ButtonStyle(
  shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
    (states) =>
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
  ),
  backgroundColor: WidgetStateProperty.all<Color>(const Color(0xffF2F2F2)),
  overlayColor: WidgetStateProperty.resolveWith<Color?>((
    Set<WidgetState> states,
  ) {
    if (states.contains(WidgetState.hovered)) {
      return Colors.blue.withValues(alpha: 0.04);
    }
    if (states.contains(WidgetState.focused) ||
        states.contains(WidgetState.pressed)) {
      return Colors.blue.withValues(alpha: 0.12);
    }
    return null; // Defer to the widget's default.
  }),
);

ButtonStyle primary2ButtonStyle = ButtonStyle(
  shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
    (states) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(0)),
  ),
  side: WidgetStateProperty.resolveWith<BorderSide>(
    (states) => BorderSide(color: Color(0xFF98C3FE).withValues(alpha: 0.8)),
  ),
  backgroundColor: WidgetStateProperty.all<Color>(
    const Color(0xFF98C3FE).withValues(alpha: 0.8),
  ),
  overlayColor: WidgetStateProperty.resolveWith<Color?>((
    Set<WidgetState> states,
  ) {
    if (states.contains(WidgetState.hovered)) {
      return Color(0xFF98C3FE).withValues(alpha: 0.8);
    }
    if (states.contains(WidgetState.focused) ||
        states.contains(WidgetState.pressed)) {
      return Color(0xFF98C3FE).withValues(alpha: 0.8);
    }
    return null;
  }),
);

ButtonStyle primary3ButtonStyle = ButtonStyle(
  shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
    (states) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(0)),
  ),
  side: WidgetStateProperty.resolveWith<BorderSide>(
    (states) => BorderSide(color: Color(0xFF98C3FE).withValues(alpha: 0.8)),
  ),
);

ButtonStyle primary4ButtonStyle = ButtonStyle(
  shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
    (states) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(0)),
  ),
  side: WidgetStateProperty.resolveWith<BorderSide>(
    (states) => BorderSide(color: Color(0xFF00FE38).withValues(alpha: 0.8)),
  ),
  backgroundColor: WidgetStateProperty.all<Color>(
    const Color(0xFF00FE38).withValues(alpha: 0.8),
  ),
  overlayColor: WidgetStateProperty.resolveWith<Color?>((
    Set<WidgetState> states,
  ) {
    if (states.contains(WidgetState.hovered)) {
      return Color(0xFF00FE38).withValues(alpha: 0.8);
    }
    if (states.contains(WidgetState.focused) ||
        states.contains(WidgetState.pressed)) {
      return Color(0xFF00FE38).withValues(alpha: 0.8);
    }
    return null;
  }),
);

TextStyle primaryTextStyle = GoogleFonts.poppins(
  fontSize: 16.0,
  fontWeight: FontWeight.w500,
);

const String kPackageId = 'rw.flipper';
final Color activeColor = Colors.blue.withValues(alpha: 0.04);

/// The paths to the app's icons.
abstract class AppIcons {
  /// Asset directory containing the app's icons.
  static const String path = 'assets';

  /// Normal icon as an SVG.
  static const String linux = '$path/$kPackageId.svg';

  /// Normal icon as an ICO.
  static const String windows = '$path/$kPackageId.ico';

  /// Normal icon with a red dot indicating a notification, as an SVG.
  static const String linuxWithNotificationBadge =
      '$path/$kPackageId-with-notification-badge.svg';

  /// Normal icon with a red dot indicating a notification, as an ICO.
  static const String windowsWithNotificationBadge =
      '$path/$kPackageId-with-notification-badge.ico';

  /// Symbolic icon as an SVG.
  static const String linuxSymbolic = '$path/$kPackageId-symbolic.svg';

  /// Symbolic icon as an ICO.
  static const String windowsSymbolic = '$path/$kPackageId-symbolic.ico';

  /// Symbolic icon with a red dot indicating a notification, as an SVG.
  static const String linuxSymbolicWithNotificationBadge =
      '$path/$kPackageId-symbolic-with-notification-badge.svg';

  /// Symbolic icon with a red dot indicating a notification, as an ICO.
  static const String windowsSymbolicWithNotificationBadge =
      '$path/$kPackageId-symbolic-with-notification-badge.ico';
}

Color getColorFromHex(String hexColor) {
  hexColor = hexColor.replaceAll("#", "");
  if (hexColor.length == 6) {
    hexColor = "FF" + hexColor;
  }
  return Color(int.parse(hexColor, radix: 16));
}
