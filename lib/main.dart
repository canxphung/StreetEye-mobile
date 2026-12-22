import 'package:material_ui/material_ui.dart';
import 'app/app.dart';
import 'app/app_config.dart';
import 'app/app_dependencies.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final dependencies = AppDependencies.fromConfig(AppConfig.fromEnvironment());
  runApp(StreetEyeApp(dependencies: dependencies));
}
