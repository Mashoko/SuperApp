import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Adds the SIL Open Font License texts of the fonts bundled in pubspec.yaml
/// to the app's licence page, as the OFL requires.
void registerBundledFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (family, asset) in const [
      ('Plus Jakarta Sans', 'assets/fonts/OFL-PlusJakartaSans.txt'),
      ('Share Tech Mono', 'assets/fonts/OFL-ShareTechMono.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([family], await rootBundle.loadString(asset));
    }
  });
}
