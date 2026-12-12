import 'package:carpool_coordinator/services/matrix_device_keys.dart';

/// In-memory implementation of [DeviceKeyStore] for testing.
class InMemoryDeviceKeyStore implements DeviceKeyStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}
