import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zxing2/qrcode.dart' hide BarcodeFormat;

import 'design.dart';
import 'share_link.dart';

/// 从图片字节里识别二维码；纯 Dart 实现，网页、桌面与手机相册共用。
Future<String?> decodeQrImage(Uint8List bytes) => compute(_decodeQr, bytes);

String? _decodeQr(Uint8List bytes) {
  var image = img.decodeImage(bytes);
  if (image == null) return null;
  const maxSide = 1600;
  if (image.width > maxSide || image.height > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide)
        : img.copyResize(image, height: maxSide);
  }
  final pixels = image
      .convert(numChannels: 4)
      .getBytes(order: img.ChannelOrder.abgr)
      .buffer
      .asInt32List();
  final source = RGBLuminanceSource(image.width, image.height, pixels);
  final hints = DecodeHints()..put(DecodeHintType.tryHarder);
  for (final src in [source, source.invert()]) {
    for (final bitmap in [
      BinaryBitmap(HybridBinarizer(src)),
      BinaryBitmap(GlobalHistogramBinarizer(src)),
    ]) {
      try {
        return QRCodeReader().decode(bitmap, hints: hints).text;
      } catch (_) {}
    }
  }
  return null;
}

/// 打开扫码弹窗。[allowCamera] 为假时（电脑）只能上传图片。
/// 扫到本平台分享链接时关闭弹窗并交给 [onShare] 在 App 内打开。
Future<void> showQrScanner({
  required BuildContext context,
  required bool darkMode,
  required bool allowCamera,
  required Iterable<String> trustedOrigins,
  required ValueChanged<Map<String, String>> onShare,
}) async {
  final params = await showGeneralDialog<Map<String, String>>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭扫码',
    barrierColor: Colors.black.withValues(alpha: darkMode ? 0.48 : 0.24),
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (ctx, _, __) => Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: PointerInterceptor(
            intercepting: interceptScenePointers,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(ctx).maybePop(),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        Center(
          child: PointerInterceptor(
            intercepting: interceptScenePointers,
            child: _QrScanDialog(
              darkMode: darkMode,
              allowCamera: allowCamera,
              trustedOrigins: trustedOrigins.toList(),
            ),
          ),
        ),
      ],
    ),
    transitionBuilder: (_, anim, __, child) => FadeTransition(
      opacity: CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
      child: child,
    ),
  );
  if (params != null) onShare(params);
}

class _QrScanDialog extends StatefulWidget {
  final bool darkMode;
  final bool allowCamera;
  final List<String> trustedOrigins;
  const _QrScanDialog({
    required this.darkMode,
    required this.allowCamera,
    required this.trustedOrigins,
  });

  @override
  State<_QrScanDialog> createState() => _QrScanDialogState();
}

class _QrScanDialogState extends State<_QrScanDialog> {
  ScanResult? result;
  String notice = '';
  bool busy = false;

  void _handle(String? text) {
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      setState(() {
        busy = false;
        result = null;
        notice = '未识别到二维码';
      });
      return;
    }
    final r = classifyScan(text, widget.trustedOrigins);
    if (r.kind == ScanKind.share) {
      Navigator.of(context).pop(r.params);
      return;
    }
    setState(() {
      busy = false;
      result = r;
      notice = '';
    });
  }

  Future<void> _pickImage() async {
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      // 让系统先缩小并转码，避免大图全尺寸解码；HEIC 在缩放时会转成 JPEG
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (file == null) {
        if (mounted) setState(() => busy = false);
        return;
      }
      final text = await decodeQrImage(await file.readAsBytes());
      final name = file.name.toLowerCase();
      if (text == null && (name.endsWith('.heic') || name.endsWith('.heif'))) {
        if (!mounted) return;
        setState(() {
          busy = false;
          result = null;
          notice = '暂不支持 HEIC 图片，请截图或转成 JPEG 后再选';
        });
        return;
      }
      _handle(text);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        busy = false;
        notice = '无法读取图片';
      });
    }
  }

  Future<void> _openCamera() async {
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const _CameraScanPage(),
      ),
    );
    if (text != null) _handle(text);
  }

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) setState(() => notice = '已复制');
    } catch (_) {
      if (mounted) setState(() => notice = '复制失败，请长按文字手动复制');
    }
  }

  Future<void> _openInBrowser(String url) async {
    var ok = false;
    try {
      ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (!ok && mounted) setState(() => notice = '无法打开浏览器');
  }

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette(widget.darkMode);
    final r = result;
    return GlassDialog(
      maxWidth: 400,
      title: '扫描二维码',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (r != null) ...[
            label(
              r.kind == ScanKind.url ? '链接' : '文字',
              size: HigTokens.footnote,
              color: p.muted,
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: p.inputFill,
                borderRadius: BorderRadius.circular(HigTokens.rControl),
                border: Border.all(color: p.glassBorder),
              ),
              child: SelectableText(
                r.raw,
                style: TextStyle(fontSize: HigTokens.subhead, color: p.ink),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (busy)
            const Center(child: CircularProgressIndicator())
          else
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                if (widget.allowCamera)
                  GlassButton(
                    primary: true,
                    icon: Icons.qr_code_scanner_rounded,
                    text: '拍照扫描',
                    onPressed: _openCamera,
                  ),
                GlassButton(
                  primary: !widget.allowCamera,
                  icon: Icons.image_outlined,
                  text: widget.allowCamera ? '从相册选择' : '上传图片',
                  onPressed: _pickImage,
                ),
              ],
            ),
          if (notice.isNotEmpty) ...[
            const SizedBox(height: 10),
            label(
              notice,
              size: HigTokens.subhead,
              color: p.muted,
              align: TextAlign.center,
            ),
          ],
        ],
      ),
      actions: [
        if (r != null)
          GlassButton(
            icon: Icons.copy_rounded,
            text: '复制',
            onPressed: () => _copy(r.raw),
          ),
        if (r != null && r.kind == ScanKind.url)
          GlassButton(
            icon: Icons.open_in_new_rounded,
            text: '在浏览器打开',
            onPressed: () => _openInBrowser(r.raw),
          ),
        GlassButton(text: '关闭', onPressed: () => Navigator.of(context).pop()),
      ],
    );
  }
}

class _CameraScanPage extends StatefulWidget {
  const _CameraScanPage();

  @override
  State<_CameraScanPage> createState() => _CameraScanPageState();
}

class _CameraScanPageState extends State<_CameraScanPage> {
  final controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool done = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (done) return;
    for (final b in capture.barcodes) {
      final v = b.rawValue;
      if (v != null && v.trim().isNotEmpty) {
        done = true;
        Navigator.of(context).pop(v);
        return;
      }
    }
  }

  Widget _error(BuildContext context, MobileScannerException e) {
    final denied = e.errorCode == MobileScannerErrorCode.permissionDenied;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                denied ? '请在系统设置中允许相机权限' : '相机无法启动',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
              if (denied &&
                  !kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.iOS) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => launchUrl(Uri.parse('app-settings:')),
                  child: const Text('打开设置'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: controller,
            onDetect: _onDetect,
            errorBuilder: _error,
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(
                  Icons.close_rounded,
                  color: Colors.white,
                  size: 28,
                ),
              ),
            ),
          ),
          const SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: 32),
                child: Text(
                  '将二维码放入画面中',
                  style: TextStyle(color: Colors.white, fontSize: 15),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
