import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'l10n.dart';
import 'workspace_client.dart';

class PairScanner extends StatefulWidget {
  const PairScanner({super.key});

  @override
  State<PairScanner> createState() => _PairScannerState();
}

class _PairScannerState extends State<PairScanner> {
  bool readingPhoto = false;
  bool finished = false;
  String message = '';

  void readBarcodes(BarcodeCapture? capture) => readLinks(
    (capture?.barcodes ?? const <Barcode>[])
        .where((barcode) => barcode.format == BarcodeFormat.qrCode)
        .map((barcode) => barcode.rawValue)
        .whereType<String>(),
  );

  void readLinks(Iterable<String> links) {
    if (!mounted || finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    for (final value in links) {
      try {
        parseDeskInvite(value);
      } on FormatException {
        continue;
      }
      finished = true;
      Navigator.pop(context, value);
      return;
    }
    final hint = tr(
      'No Billdesk pairing information found. Scan the QR code under “Connect phone” in Billdesk on the computer.',
    );
    if (message != hint) setState(() => message = hint);
  }

  Future<void> readPhoto() async {
    if (readingPhoto || finished) return;
    setState(() {
      readingPhoto = true;
      message = '';
    });
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
        maxWidth: 2560,
        maxHeight: 2560,
      );
      if (!mounted || file == null) return;
      if (Platform.isIOS) {
        final links = await const MethodChannel(
          'billdesk/vision',
        ).invokeListMethod<String>('readQrCodes', file.path);
        readLinks(links ?? const []);
      } else {
        final capture = await MobileScannerPlatform.instance.analyzeImage(
          file.path,
          formats: const [BarcodeFormat.qrCode],
        );
        readBarcodes(capture);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => message = tr(
            'Could not read this image. Choose a clear screenshot of the QR code.',
          ),
        );
      }
    } finally {
      if (mounted && !finished) setState(() => readingPhoto = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Scan to pair'))),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: MobileScanner(
              onDetect: (capture) {
                if (!readingPhoto) readBarcodes(capture);
              },
              tapToFocus: true,
              overlayBuilder: (_, box) => Center(
                child: SizedBox.square(
                  dimension: box.biggest.shortestSide * .72,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ),
              errorBuilder: (_, error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied
                        ? tr(
                            'Camera access is off. Enable it in system settings or select a QR code from Photos.',
                          )
                        : tr(
                            'Camera unavailable. Select a QR code from Photos or enter the code manually.',
                          ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message.isEmpty
                        ? tr(
                            'Place the pairing QR code on your computer inside the frame',
                          )
                        : message,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  children: [
                    OutlinedButton.icon(
                      onPressed: readingPhoto ? null : readPhoto,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: Text(
                        readingPhoto ? tr('Reading…') : tr('Scan from Photos'),
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr('Enter manually')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
