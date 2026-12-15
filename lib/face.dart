import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:face_detection_tflite/face_detection_tflite.dart';

class FaceReader {
  Future<FaceDetector>? _model;

  Future<Float32List?> read(CameraImage image) async {
    final detector = await (_model ??= FaceDetector.create(
      model: FaceDetectionModel.frontCamera,
    ));
    final plane = image.planes.single;
    final width = image.width;
    final height = image.height;
    // iOS BGRA rows can have padding. Keep detection and embedding on the same frame.
    final pixels = Uint8List(width * height * 3);
    var dest = 0;
    for (var row = 0; row < height; row++) {
      var src = row * plane.bytesPerRow;
      for (var x = 0; x < width; x++, src += 4) {
        pixels[dest++] = plane.bytes[src];
        pixels[dest++] = plane.bytes[src + 1];
        pixels[dest++] = plane.bytes[src + 2];
      }
    }
    final faces = await detector.detectFacesFromMatBytes(
      pixels,
      width: width,
      height: height,
      mode: FaceDetectionMode.standard,
    );
    if (faces.length != 1) return null;
    return detector.getFaceEmbeddingFromMatBytes(
      faces.single,
      pixels,
      width: width,
      height: height,
    );
  }

  bool matches(Float32List a, Float32List b) =>
      FaceDetector.compareFaces(a, b) >= 0.55;
}
