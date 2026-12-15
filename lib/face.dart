import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:face_detection_tflite/face_detection_tflite.dart';

class FaceReader {
  Future<FaceDetector>? _model;

  Future<({Float32List embedding, bool rotated})?> read(
    CameraImage image, {
    required bool rotated,
  }) async {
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
    Future<List<Face>> detect() => detector.detectFacesFromMatBytes(
      pixels,
      width: width,
      height: height,
      mode: FaceDetectionMode.standard,
    );
    if (rotated) rotateBgr180(pixels);
    var faces = await detect();
    // Never retry a multiple-face frame as a single-face candidate.
    if (faces.isEmpty) {
      rotateBgr180(pixels);
      rotated = !rotated;
      faces = await detect();
    }
    if (faces.length != 1) return null;
    final embedding = await detector.getFaceEmbeddingFromMatBytes(
      faces.single,
      pixels,
      width: width,
      height: height,
    );
    return (embedding: embedding, rotated: rotated);
  }

  bool matches(Float32List a, Float32List b) =>
      FaceDetector.compareFaces(a, b) >= 0.55;
}

// Reverse pixel order while preserving the B, G and R channels of each pixel.
void rotateBgr180(Uint8List pixels) {
  for (
    int left = 0, right = pixels.length - 3;
    left < right;
    left += 3, right -= 3
  ) {
    for (var channel = 0; channel < 3; channel++) {
      final value = pixels[left + channel];
      pixels[left + channel] = pixels[right + channel];
      pixels[right + channel] = value;
    }
  }
}
