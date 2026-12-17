import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:cupertino_ui/cupertino_ui.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:share_plus/share_plus.dart';

import 'face.dart';

void main() => runApp(
  const CupertinoApp(
    debugShowCheckedModeBanner: false,
    theme: CupertinoThemeData(primaryColor: Color(0xff5952cb)),
    home: Vault(),
  ),
);

class Vault extends StatefulWidget {
  const Vault({super.key});
  @override
  State<Vault> createState() => _VaultState();
}

class _VaultState extends State<Vault> with WidgetsBindingObserver {
  final storage = const FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final reader = FaceReader();
  final auth = LocalAuthentication();
  final clock = Stopwatch()..start();
  CameraController? camera;
  Timer? expiry;
  late final grace = FaceGrace(clock, lock);
  int session = 0, lastFrame = -1000, verifiedAt = -1000, hits = 0;
  bool starting = false, analyzing = false, visible = false, failed = false;
  String biometric = '생체 인증';
  Size? windowSize;
  int displayRevision = 0;
  bool rotated = false;
  String message = '생체 인증으로 본인을 확인한 뒤 전면 카메라로\n메모를 사용하는 동안 얼굴을 확인해요.';
  Float32List? profile, candidate;
  List<String> notes = [];
  int? selected;
  String query = '';
  final editor = TextEditingController();
  Future<void> writes = Future.value();

  bool get active =>
      visible &&
      !grace.waiting &&
      clock.elapsedMilliseconds - verifiedAt < 1000;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    loadBiometric();
  }

  Future<void> loadBiometric() async {
    try {
      final types = await auth.getAvailableBiometrics();
      if (mounted) setState(() => biometric = biometricName(types));
    } catch (_) {
      // Authentication on tap can retry when the device becomes available.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    windowSize = View.of(context).physicalSize;
  }

  @override
  void didChangeMetrics() {
    final size = View.of(context).physicalSize;
    if (size == windowSize) return;
    windowSize = size;
    displayRevision++;
    if (camera != null) awaitFace(cover: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Face ID and permission prompts may briefly deactivate the scene.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        (state == AppLifecycleState.inactive && camera != null)) {
      lock();
    }
  }

  void lock([String reason = '메모가 잠겼어요']) {
    session++;
    expiry?.cancel();
    grace.reset();
    unawaited(camera?.dispose());
    camera = null;
    visible = false;
    candidate = profile = null;
    hits = 0;
    selected = null;
    query = '';
    editor.clear();
    notes = [];
    setState(() => message = reason);
  }

  @override
  void dispose() {
    session++;
    WidgetsBinding.instance.removeObserver(this);
    expiry?.cancel();
    grace.reset();
    unawaited(camera?.dispose());
    editor.dispose();
    super.dispose();
  }

  void awaitFace({int? lostAt, bool cover = false}) {
    if (camera == null) return;
    hits = 0;
    candidate = null;
    expiry?.cancel();
    final wasWaiting = grace.waiting;
    grace.begin(lostAt ?? clock.elapsedMilliseconds);
    if (visible && (!wasWaiting || cover)) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        if (cover) {
          visible = false;
          message = '카메라 사용 중 · 혼자서 정면을 봐 주세요.';
        }
      });
    }
  }

  Future<void> start() async {
    if (starting || camera != null) return;
    final id = ++session;
    setState(() => starting = true);
    try {
      final types = await auth.getAvailableBiometrics();
      if (id != session) return;
      biometric = biometricName(types);
      if (types.isEmpty ||
          !await auth.authenticate(
            localizedReason: '메모를 열려면 본인을 인증해 주세요.',
            biometricOnly: true,
          )) {
        if (id == session) lock('설정에서 생체 인증을 확인하고 다시 시도해 주세요.');
        return;
      }
      await writes;
      final stored = await storage.read(key: 'profile');
      final saved = await storage.read(key: 'notes');
      final front = (await availableCameras()).firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
      );
      if (id != session) return;
      final controller = CameraController(
        front,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.bgra8888,
      );
      try {
        await controller.initialize();
      } catch (_) {
        await controller.dispose();
        rethrow;
      }
      if (id != session ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        await controller.dispose();
        return;
      }
      camera = controller;
      if (stored != null) {
        profile = Float32List.fromList(
          (jsonDecode(stored) as List).cast<double>(),
        );
      }
      notes =
          pending?.toList() ??
          (saved == null ? [] : (jsonDecode(saved) as List).cast<String>());
      setState(
        () => message = profile == null
            ? '얼굴 등록 중 · 혼자서 정면을 봐 주세요.'
            : '얼굴 확인 중 · 정면을 바라봐 주세요.',
      );
      awaitFace();
      await controller.startImageStream((frame) => check(frame, id));
    } on CameraException {
      if (id == session) lock('설정에서 카메라 접근을 허용해 주세요.');
    } catch (_) {
      if (id == session) lock('인증이나 저장소를 확인할 수 없어요. 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => starting = false);
    }
  }

  Future<void> check(CameraImage frame, int id) async {
    final now = clock.elapsedMilliseconds;
    if (id != session || analyzing || now - lastFrame < 180) return;
    lastFrame = now;
    final revision = displayRevision;
    analyzing = true;
    try {
      final result = await reader.read(frame, rotated: rotated);
      if (id != session || revision != displayRevision) return;
      if (result == null || clock.elapsedMilliseconds - now >= 1000) {
        awaitFace();
        return;
      }
      if (rotated != result.rotated) {
        awaitFace();
        rotated = result.rotated;
      }
      final sample = result.embedding;
      final reference = profile ?? candidate ?? sample;
      if (!reader.matches(reference, sample)) {
        awaitFace();
        return;
      }
      candidate ??= sample;
      if (++hits < 2) return;
      if (profile == null) {
        await storage.write(key: 'profile', value: jsonEncode(reference));
        if (id != session) return;
        profile = reference;
        hits = 0;
        return;
      }
      final refresh = !visible || grace.waiting;
      if (grace.expired) {
        lock();
        return;
      }
      verifiedAt = now;
      grace.reset();
      expiry?.cancel();
      expiry = Timer(
        Duration(milliseconds: 1000 - (clock.elapsedMilliseconds - now)),
        () => awaitFace(lostAt: now),
      );
      if (refresh) setState(() => visible = true);
    } catch (_) {
      if (id == session) lock('얼굴 확인이 중단됐어요. 다시 시도해 주세요.');
    } finally {
      analyzing = false;
    }
  }

  List<String>? pending;
  void save() {
    final revision = notes.toList();
    pending = revision;
    final snapshot = jsonEncode(notes);
    writes = writes.then((_) async {
      try {
        await storage.write(key: 'notes', value: snapshot);
        if (identical(revision, pending)) pending = null;
        failed = false;
      } catch (_) {
        failed = true;
      }
      if (mounted && visible) setState(() {});
    });
  }

  void open(int index) {
    if (!active) return;
    query = '';
    editor.text = notes[index];
    setState(() => selected = index);
  }

  Future<void> share() async {
    if (!active) return;
    final range = editor.selection;
    final text = range.isValid && !range.isCollapsed
        ? range.textInside(editor.text)
        : editor.text;
    if (text.trim().isEmpty) return;
    lock();
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          sharePositionOrigin: Rect.fromCenter(
            center: MediaQuery.sizeOf(context).center(Offset.zero),
            width: 1,
            height: 1,
          ),
        ),
      );
    } catch (_) {
      if (mounted && camera == null) {
        setState(() => message = '공유 메뉴를 열 수 없어요.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        leading:
            visible &&
                !grace.waiting &&
                selected != null &&
                !useSplitView(MediaQuery.sizeOf(context))
            ? CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: () => setState(() => selected = null),
                child: const Text('목록'),
              )
            : null,
        middle: Text(
          !visible
              ? 'Veil'
              : grace.waiting
              ? '잠금 대기 중'
              : '얼굴 확인 중',
        ),
        trailing: camera == null
            ? null
            : CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: lock,
                child: const Text('잠그기'),
              ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: visible
              ? IgnorePointer(ignoring: grace.waiting, child: workspace())
              : Center(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        Image.asset(
                          'assets/brand/veil-scan.png',
                          width: 160,
                          height: 160,
                          excludeFromSemantics: true,
                        ),
                        if (camera != null)
                          const Padding(
                            padding: EdgeInsets.only(top: 12),
                            child: CupertinoActivityIndicator(),
                          ),
                        const SizedBox(height: 24),
                        Text(
                          '나만의 메모',
                          style: CupertinoTheme.of(context)
                              .textTheme
                              .navLargeTitleTextStyle,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: CupertinoColors.secondaryLabel,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 28),
                        if (starting)
                          const CupertinoActivityIndicator()
                        else if (camera == null) ...[
                          CupertinoButton.filled(
                            onPressed: start,
                            child: Text(
                              biometric == '생체 인증'
                                  ? '생체 인증으로 시작'
                                  : '$biometric로 시작',
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            '처음에는 얼굴 특징값을 이 iPhone에 등록해요.\n카메라 영상은 저장하지 않아요.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: CupertinoColors.secondaryLabel,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget workspace() {
    final index = selected;
    final list = Column(
      children: [
        CupertinoSearchTextField(
          placeholder: '메모 검색',
          onChanged: (s) => setState(() => query = s),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final (i, note) in notes.indexed)
                if (note.contains(query))
                  CupertinoListTile(
                    title: Text(
                      note.trim().isEmpty ? '새 메모' : note.split('\n').first,
                      maxLines: 1,
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => open(i),
                  ),
            ],
          ),
        ),
        CupertinoButton.filled(
          onPressed: () {
            if (!active) return;
            notes.insert(0, '');
            query = '';
            open(0);
          },
          child: const Text('새 메모 쓰기'),
        ),
      ],
    );
    return Column(
      children: [
        if (failed)
          CupertinoButton(
            onPressed: () {
              if (active) save();
            },
            child: const Text('저장 실패 · 다시 저장'),
          ),
        Expanded(
          child: NoteLayout(
            list: list,
            editor: index == null
                ? null
                : Column(
                    children: [
                      Expanded(
                        child: CupertinoTextField(
                          controller: editor,
                          placeholder: '첫 줄에 제목을 적어 주세요',
                          decoration: null,
                          expands: true,
                          maxLines: null,
                          textAlignVertical: TextAlignVertical.top,
                          autocorrect: false,
                          enableSuggestions: false,
                          onChanged: (value) {
                            if (!active) {
                              editor.text = notes[index];
                              return;
                            }
                            notes[index] = value;
                            save();
                          },
                        ),
                      ),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          CupertinoButton(
                            onPressed: () {
                              if (!active) return;
                              notes.removeAt(index);
                              setState(() => selected = null);
                              save();
                            },
                            child: const Text(
                              '삭제',
                              style: TextStyle(
                                color: CupertinoColors.systemRed,
                              ),
                            ),
                          ),
                          ValueListenableBuilder(
                            valueListenable: editor,
                            builder: (_, value, child) => CupertinoButton(
                              onPressed: value.text.trim().isEmpty
                                  ? null
                                  : share,
                              child: Text(
                                value.selection.isCollapsed
                                    ? '전체 공유'
                                    : '선택한 문장 공유',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

String biometricName(List<BiometricType> types) {
  if (types.contains(BiometricType.fingerprint)) return 'Touch ID';
  if (types.contains(BiometricType.face)) return 'Face ID';
  return '생체 인증';
}

bool useSplitView(Size size) => size.shortestSide >= 580 && size.width >= 620;

class NoteLayout extends StatelessWidget {
  const NoteLayout({super.key, required this.list, this.editor});
  final Widget list;
  final Widget? editor;

  @override
  Widget build(BuildContext context) {
    if (!useSplitView(MediaQuery.sizeOf(context))) return editor ?? list;
    return Row(
      children: [
        Expanded(flex: 2, child: list),
        Container(
          width: 1,
          margin: const EdgeInsets.symmetric(horizontal: 14),
          color: CupertinoColors.separator.resolveFrom(context),
        ),
        Expanded(
          flex: 3,
          child: editor ?? const Center(child: Text('메모를 선택해 주세요')),
        ),
      ],
    );
  }
}

/// The first missed frame starts the window. Repeated misses cannot extend it.
class FaceGrace {
  FaceGrace(this.clock, this.onLock);
  final Stopwatch clock;
  final VoidCallback onLock;
  Timer? _timer;
  int _deadline = 0;
  bool get waiting => _timer != null;
  bool get expired => waiting && clock.elapsedMilliseconds >= _deadline;

  void begin(int lostAt) {
    if (waiting) return;
    _deadline = lostAt + 5000;
    _timer = Timer(
      Duration(milliseconds: _deadline - clock.elapsedMilliseconds),
      onLock,
    );
  }

  void reset() {
    _timer?.cancel();
    _timer = null;
  }
}
