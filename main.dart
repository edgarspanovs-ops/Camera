import 'package:flutter/material.dart';
​import 'package:camera/camera.dart';
​import 'package:permission_handler/permission_handler.dart';
​Future<void> main() async {
WidgetsFlutterBinding.ensureInitialized();
await Permission.camera.request();
final cameras = await availableCameras();
runApp(CameraApp(cameras: cameras));
}
​class CameraApp extends StatefulWidget {
final List<CameraDescription> cameras;
CameraApp({required this.cameras});
​@override
_CameraAppState createState() => _CameraAppState();
}
​class _CameraAppState extends State<CameraApp> {
late CameraController controller;
​@override
void initState() {
super.initState();
controller = CameraController(
widget.cameras.first,
ResolutionPreset.medium,
);
controller.initialize().then((_) {
if (!mounted) return;
setState(() {});
});
}
​@override
void dispose() {
controller.dispose();
super.dispose();
}
​@override
Widget build(BuildContext context) {
if (!controller.value.isInitialized) {
return Container();
}
return MaterialApp(
home: Scaffold(
body: CameraPreview(controller),
),
);
}
}
