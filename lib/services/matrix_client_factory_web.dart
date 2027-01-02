import 'package:matrix/matrix.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

/// Initializes Vodozemac WASM bindings loaded from `web/pkg/` (`./pkg/`).
///
/// Uses `package:vodozemac` directly because `flutter_vodozemac` imports
/// `dart:io` unconditionally.
Future<void> initVodozemac() async {
  if (!vod.isInitialized()) {
    await vod.init(wasmPath: './pkg/');
  }
}

/// Opens the IndexedDB-backed [MatrixSdkDatabase] on Web.
Future<MatrixSdkDatabase> openMatrixDatabase(String name) =>
    MatrixSdkDatabase.init(name);
