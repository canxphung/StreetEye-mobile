import 'package:permission_handler/permission_handler.dart' as ph;

/// Simplified permission state decoupled from `permission_handler` for testing.
enum AppPermissionStatus {
  granted,
  denied,
  permanentlyDenied,
}

/// Abstracts Android runtime permissions used in A2, C19 (K01), and E2/E3.
abstract interface class PermissionService {
  Future<AppPermissionStatus> locationWhenInUseStatus();
  Future<AppPermissionStatus> requestLocationWhenInUse();
  Future<AppPermissionStatus> locationAlwaysStatus();
  Future<AppPermissionStatus> requestLocationAlways();
  Future<AppPermissionStatus> notificationStatus();
  Future<AppPermissionStatus> requestNotification();
  Future<AppPermissionStatus> cameraStatus();
  Future<AppPermissionStatus> requestCamera();
  Future<bool> openAppSettings();
}

class DevicePermissionService implements PermissionService {
  const DevicePermissionService();

  static AppPermissionStatus _map(ph.PermissionStatus status) {
    if (status.isGranted || status.isLimited || status.isProvisional) {
      return AppPermissionStatus.granted;
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      return AppPermissionStatus.permanentlyDenied;
    }
    return AppPermissionStatus.denied;
  }

  @override
  Future<AppPermissionStatus> locationWhenInUseStatus() async =>
      _map(await ph.Permission.locationWhenInUse.status);

  @override
  Future<AppPermissionStatus> requestLocationWhenInUse() async =>
      _map(await ph.Permission.locationWhenInUse.request());

  @override
  Future<AppPermissionStatus> locationAlwaysStatus() async =>
      _map(await ph.Permission.locationAlways.status);

  @override
  Future<AppPermissionStatus> requestLocationAlways() async =>
      _map(await ph.Permission.locationAlways.request());

  @override
  Future<AppPermissionStatus> notificationStatus() async =>
      _map(await ph.Permission.notification.status);

  @override
  Future<AppPermissionStatus> requestNotification() async =>
      _map(await ph.Permission.notification.request());

  @override
  Future<AppPermissionStatus> cameraStatus() async =>
      _map(await ph.Permission.camera.status);

  @override
  Future<AppPermissionStatus> requestCamera() async =>
      _map(await ph.Permission.camera.request());

  @override
  Future<bool> openAppSettings() => ph.openAppSettings();
}
