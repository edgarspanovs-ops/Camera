import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Permission.camera.request();
  final cameras = await availableCameras();
  runApp(CameraApp(cameras: cameras));
}

class CameraApp extends StatefulWidget {
  final List<CameraDescription> cameras;
  const CameraApp({super.key, required this.cameras});

  @override
  State<CameraApp> createState() => _CameraAppState();
}

class _CameraAppState extends State<CameraApp> {
  CameraController? controller;
  String? errorMessage;

  @override
  void initState() {
    super.initState();
    if (widget.cameras.isEmpty) {
      errorMessage = 'No cameras found.';
      return;
    }
    controller = CameraController(
      widget.cameras.first,
      ResolutionPreset.medium,
    );
    controller!.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
    }).catchError((e) {
      if (!mounted) return;
      setState(() => errorMessage = 'Camera error: $e');
    });
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (errorMessage != null) {
      body = Center(child: Text(errorMessage!));
    } else if (controller == null || !controller!.value.isInitialized) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = CameraPreview(controller!);
    }

    return MaterialApp(
      home: Scaffold(body: body),
    );
  }
}
