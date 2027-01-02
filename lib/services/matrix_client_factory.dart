import 'package:matrix/matrix.dart';

import 'matrix_client_factory_web.dart'
    if (dart.library.io) 'matrix_client_factory_native.dart'
    if (dart.library.js_interop) 'matrix_client_factory_web.dart';

/// Database name shared by native SQLite and Web IndexedDB stores.
const String matrixDatabaseName = 'carpool_matrix';

/// Initializes Vodozemac crypto and opens the platform Matrix SDK database,
/// returning a configured [Client] instance.
///
/// In `matrix ^21.0.0`, encryption is enabled automatically during
/// [Client.init] when Vodozemac is initialized (`vod.isInitialized()`).
/// [ShareKeysWith.crossVerifiedIfEnabled] is the SDK enum value enforcing
/// cross-signing when enabled; rooms requiring verified-devices-only (PII
/// grants and Active Route GPS) must additionally enforce verification before
/// sending or set `client.shareKeysWith = ShareKeysWith.verifiedOnly`.
Future<Client> createMatrixClient({required String clientName}) async {
  await initVodozemac();
  final database = await openMatrixDatabase(matrixDatabaseName);
  return Client(
    clientName,
    database: database,
    shareKeysWith: ShareKeysWith.crossVerifiedIfEnabled,
  );
}
