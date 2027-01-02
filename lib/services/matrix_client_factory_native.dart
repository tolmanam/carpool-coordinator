import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vod;
import 'package:matrix/matrix.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

/// Initializes native Vodozemac bindings via `flutter_vodozemac`.
Future<void> initVodozemac() => vod.init();

/// Opens the native SQLite-backed [MatrixSdkDatabase] in app support storage.
Future<MatrixSdkDatabase> openMatrixDatabase(String name) async {
  final supportDir = await getApplicationSupportDirectory();
  final dbPath = p.join(supportDir.path, 'matrix_sdk.db');
  final db = await sqflite.openDatabase(dbPath);
  return MatrixSdkDatabase.init(name, database: db);
}
