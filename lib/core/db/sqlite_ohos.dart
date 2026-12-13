import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart';

/// Teaches package:sqlite3 where to find SQLite on HarmonyOS.
///
/// Its loader switches on [Platform.operatingSystem] and throws
/// `UnsupportedError('Unsupported platform: ohos')` for anything it does not know, before it ever
/// tries to open a library. The HAP ships `libsqlite3.so` (built from the amalgamation by
/// `scripts/ohos/build_sqlite_ohos.sh`) next to the app's other libraries, so a plain name lookup
/// finds it.
///
/// Called once, before the database is opened; a no-op on every other platform.
void configureSqliteForOhos() {
  if (Platform.operatingSystem != 'ohos') return;
  open.overrideForAll(() => DynamicLibrary.open('libsqlite3.so'));
}
