/// Build-time configuration, injected with `--dart-define-from-file=.env`
/// (see `.env.example` and `scripts/build-apk.ps1`). Nothing is hard-coded in
/// source.
///
/// None of these values grants privileged access: the Supabase publishable
/// key is designed to ship inside client apps (Row Level Security protects
/// the data), and the Firebase values only identify the app to FCM.
abstract final class Env {
  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabasePublishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

  /// Firebase app settings (from google-services.json via
  /// scripts/firebase-env.ps1). Passed to Firebase directly at start-up, so
  /// push does not depend on Gradle-generated Android resources.
  static const String firebaseAppId = String.fromEnvironment('FIREBASE_APP_ID');
  static const String firebaseApiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const String firebaseSenderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const String firebaseProjectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

  /// `version:` from pubspec.yaml, passed by scripts/build-apk.ps1 and
  /// build-aab.ps1. Empty in builds made another way.
  static const String appVersion = String.fromEnvironment('APP_VERSION');

  /// Optional public link to this app's source code, shown in Settings >
  /// About (not required: no dependency is copyleft-licensed).
  static const String sourceCodeUrl = String.fromEnvironment('SOURCE_CODE_URL');

  /// Where this build is distributed: 'website' (scripts/build-apk.ps1) or
  /// 'play' (scripts/build-aab.ps1). Empty for `flutter run` builds.
  static const String distribution = String.fromEnvironment('DISTRIBUTION');

  /// The donation card exists only in the APK from the website. Google Play
  /// exempts only tax-exempt donations from Play billing and has removed
  /// apps over donation buttons, so the Play build asks for no money at all.
  static bool get donationsAllowed => distribution == 'website';

  /// Optional https link to a donation page (Settings > Support BVM, website
  /// APK only). Empty: the card says donations open soon.
  static const String donationUrl = String.fromEnvironment('DONATION_URL');

  /// Optional: the e-mail of the account given to Google Play's reviewers
  /// (Play Console > App content > App access). That one address signs in
  /// with a password set in the Supabase dashboard instead of an e-mail
  /// code, because reviewers cannot receive codes. Every other address
  /// keeps using codes; the server accepts passwords only for accounts that
  /// have one, and no normal account has one.
  static const String reviewEmail = String.fromEnvironment('REVIEW_EMAIL');

  /// [donationUrl] when it is a valid https link, otherwise null.
  static Uri? get donationUri {
    final uri = Uri.tryParse(donationUrl.trim());
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty ? uri : null;
  }

  /// Optional https link put into "Invite a friend" messages (the website or
  /// the Play Store page).
  static const String inviteUrl = String.fromEnvironment('INVITE_URL');

  /// The public website repository (owner/name), see scripts/publish-website.ps1.
  static const String websiteRepo = String.fromEnvironment('WEBSITE_REPO');

  /// Link for invitations: [inviteUrl], else the GitHub Pages address of
  /// [websiteRepo], else null.
  static Uri? get inviteUri {
    final explicit = Uri.tryParse(inviteUrl.trim());
    if (explicit != null && explicit.scheme == 'https' && explicit.host.isNotEmpty) return explicit;
    final match = RegExp(r'^([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)$').firstMatch(websiteRepo.trim());
    if (match == null) return null;
    final owner = match.group(1)!.toLowerCase();
    final name = match.group(2)!;
    final host = '$owner.github.io';
    return name.toLowerCase() == host ? Uri.https(host, '/') : Uri.https(host, '/$name/');
  }

  static bool get isConfigured {
    final uri = Uri.tryParse(supabaseUrl);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        supabasePublishableKey.isNotEmpty;
  }

  static bool get pushConfigured => firebaseAppId.isNotEmpty;

  /// Names of Firebase values missing from the build (empty when complete).
  static List<String> get missingFirebaseValues => [
        if (firebaseAppId.isEmpty) 'FIREBASE_APP_ID',
        if (firebaseApiKey.isEmpty) 'FIREBASE_API_KEY',
        if (firebaseSenderId.isEmpty) 'FIREBASE_MESSAGING_SENDER_ID',
        if (firebaseProjectId.isEmpty) 'FIREBASE_PROJECT_ID',
      ];
}
