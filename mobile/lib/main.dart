import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:file_selector/file_selector.dart' show XTypeGroup, openFiles;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';

import 'bill.dart';
import 'client_ledger.dart';
import 'desk_style.dart';
import 'desktop/desktop_app.dart';
import 'desktop/desktop_preferences.dart';
import 'incoming_intake.dart';
import 'l10n.dart';
import 'ledger.dart';
import 'review.dart';
import 'workspace_client.dart';
import 'workspace_dialog.dart';

bool get isDesktopPlatform =>
    !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadTranslations();
  await restoreLanguage();
  if (isDesktopPlatform) await restoreDesktopTheme();
  runApp(isDesktopPlatform ? const DesktopWorkbenchApp() : const BilldeskApp());
}

class BilldeskApp extends StatelessWidget {
  final Widget? home;
  const BilldeskApp({super.key, this.home});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Locale>(
    valueListenable: appLocale,
    builder: (context, locale, _) => MaterialApp(
      title: tr('Billdesk'),
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: const [chinese, english],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: deskTheme(),
      home: home ?? const Inbox(),
    ),
  );
}

class Inbox extends StatefulWidget {
  final Ledger? initialHome;
  final Ledger? initialBook;
  final IncomingIntakeBridge? intakeBridge;
  final Future<XFile?> Function()? cameraPicker;
  final Future<List<XFile>> Function()? galleryPicker;
  final Future<List<XFile>> Function()? filePicker;
  final bool enableAppLinks;
  final bool enablePeriodicSync;

  const Inbox({
    super.key,
    this.initialHome,
    this.initialBook,
    this.intakeBridge,
    this.cameraPicker,
    this.galleryPicker,
    this.filePicker,
    this.enableAppLinks = true,
    this.enablePeriodicSync = true,
  });

  @override
  State<Inbox> createState() => _InboxState();
}

class _InboxState extends State<Inbox> with WidgetsBindingObserver {
  final picker = ImagePicker();
  final searchController = TextEditingController();
  late final IncomingIntakeBridge _intake;
  late final bool _ownsIntake;

  Ledger? book, home;
  Timer? timer;
  StreamSubscription<Uri>? linkSubscription;
  StreamSubscription<void>? intakeSubscription;

  bool browserPairRequested = false, pairingOpen = false;
  bool reviewing = false;
  bool _drainingIntake = false;
  bool _pendingIntakeDrain = false;

  Object? syncFailure;
  String searchQuery = '';
  List<Bill> bills = [];
  ClientCatalogSnapshot _catalog = const ClientCatalogSnapshot(
    presence: ClientCatalogPresence.unknown,
  );
  int? _scanClientId;
  bool filtersOpen = false;
  String filterClientId = '';
  String filterDirection = '';
  String filterCategory = '';
  final filterKind = TextEditingController();
  final filterTag = TextEditingController();
  int tab = 0;
  bool busy = true;
  String Function()? progress;
  Object? launchFailure;

  // Tracks fast photo-after-photo capture session without forcing full-screen review after each shot.
  final List<int> _burstBillIds = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsIntake = widget.intakeBridge == null;
    _intake = widget.intakeBridge ?? MethodChannelIncomingIntake();
    intakeSubscription = _intake.onIncoming.listen((_) {
      if (mounted && book != null) {
        unawaited(drainIncomingReceipts(announce: true));
      }
    });
    if (widget.enableAppLinks) {
      linkSubscription = AppLinks().uriLinkStream.listen((uri) {
        if (mounted &&
            !pairingOpen &&
            uri.toString() == 'com.billdesk.qingzhang://pair') {
          setState(() => browserPairRequested = true);
        }
      });
    }
    _start();
    if (widget.enablePeriodicSync) {
      timer = Timer.periodic(const Duration(seconds: 6), (_) {
        if (!busy &&
            !reviewing &&
            book?.remote != null &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
          unawaited(syncDesk());
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && book != null) {
      unawaited(drainIncomingReceipts(announce: true));
      if (!busy && !reviewing && book?.remote != null) {
        unawaited(syncDesk());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    linkSubscription?.cancel();
    intakeSubscription?.cancel();
    searchController.dispose();
    filterKind.dispose();
    filterTag.dispose();
    if (_ownsIntake) _intake.dispose();
    super.dispose();
  }

  void status(String Function() value) {
    if (mounted) setState(() => progress = value);
  }

  void notice(String value) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(value)));
    }
  }

  Future<void> refresh() async {
    final current = book;
    if (current == null) return;
    final values = await current.all();
    final snapshot = await current.readClientCatalog();
    final hint = await current.scanClientHint();
    if (!mounted || current != book) return;
    final known = snapshot.clients.any((client) => client.id == hint);
    if (snapshot.presence == ClientCatalogPresence.present &&
        hint != null &&
        !known) {
      unawaited(current.setScanClientHint(null));
    }
    setState(() {
      bills = values;
      _catalog = snapshot;
      _scanClientId =
          snapshot.presence == ClientCatalogPresence.present && known
          ? hint
          : null;
    });
  }

  int? _captureHint() =>
      _catalog.presence == ClientCatalogPresence.present ? _scanClientId : null;

  DocFilter _billFilter() => DocFilter(
    clientId: filterClientId,
    invoiceKind: filterKind.text.trim(),
    direction: filterDirection,
    category: filterCategory,
    tag: filterTag.text.trim(),
  );

  Future<void> _chooseScanClient(int? id) async {
    final current = book;
    if (current == null) return;
    await current.setScanClientHint(id);
    if (!mounted || current != book) return;
    setState(() => _scanClientId = id);
  }

  Future<void> _start() async {
    setState(() {
      busy = true;
      launchFailure = null;
    });
    try {
      home ??= widget.initialHome ?? await Ledger.open();
      if (widget.initialBook != null) {
        book = widget.initialBook;
      } else {
        final client = await home!.remembered();
        book = client == null ? home : await Ledger.open(remote: client);
      }
      await refresh();
      if (widget.initialBook == null && Platform.isAndroid) {
        final lost = await picker.retrieveLostData();
        if (lost.files != null) {
          for (final file in lost.files!) {
            await addFile(file, pdf: false, sourceKind: 'camera');
          }
        } else if (lost.exception != null) {
          notice(
            tr('Image selection was interrupted. You can take another photo.'),
          );
        }
      }
      await drainIncomingReceipts(announce: true, manageBusy: false);
      await processPending();
      await syncDesk();
    } catch (e) {
      if (mounted) setState(() => launchFailure = e);
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<void> processPending() async {
    final current = book;
    if (current == null) return;
    for (final bill in (await current.all()).reversed.where(
      (b) => b.state == 'pending' && b.remoteId == null,
    )) {
      if (current != book) return;
      await current.recognize(bill, (s) => status(() => '${bill.name} · $s'));
      await refresh();
    }
  }

  static bool _looksLikePdf(Uint8List bytes, String name, String kind) {
    if (kind == 'application/pdf') return true;
    if (bytes.length >= 5 &&
        ascii.decode(bytes.take(5).toList(), allowInvalid: true) == '%PDF-') {
      return true;
    }
    return name.toLowerCase().endsWith('.pdf');
  }

  Future<({int id, bool fresh})> addFile(
    XFile f, {
    required bool pdf,
    required String sourceKind,
  }) async {
    if (await f.length() > 20 * 1024 * 1024) {
      throw FormatException(tr('File size limit: 20 MB'));
    }
    final bytes = await f.readAsBytes();
    final isPdf = pdf || _looksLikePdf(bytes, f.name, '');
    return book!.add(
      bytes,
      f.name,
      pdf: isPdf,
      sourceKind: sourceKind,
      clientHint: _captureHint(),
    );
  }

  /// Drains staged files from iOS Share Extension / Files Open In or Android Share/View.
  /// Items are acknowledged ONLY after durable persistence into Ledger (or permanent validation error).
  Future<void> drainIncomingReceipts({
    bool announce = false,
    bool manageBusy = true,
  }) async {
    final current = book;
    if (current == null) return;
    if (_drainingIntake) {
      _pendingIntakeDrain = true;
      return;
    }
    _drainingIntake = true;
    var didSetBusy = false;
    try {
      do {
        _pendingIntakeDrain = false;
        final staged = await _intake.drain();
        if (staged.isEmpty) break;
        if (manageBusy && mounted && !busy) {
          didSetBusy = true;
          setState(() {
            busy = true;
            progress = () => tr('Receiving shared documents');
          });
        }
        var imported = 0;
        var duplicates = 0;
        final errors = <String>[];
        for (final item in staged) {
          if (item.hasError) {
            errors.add(
              item.error.isEmpty
                  ? tr('Could not import {0}', [item.name])
                  : item.error,
            );
            await _intake.acknowledge(item.id);
            continue;
          }
          final file = File(item.path);
          if (!await file.exists()) {
            errors.add(tr('Original file missing for {0}', [item.name]));
            await _intake.acknowledge(item.id);
            continue;
          }
          try {
            final bytes = await file.readAsBytes();
            final isPdf = _looksLikePdf(bytes, item.name, item.kind);
            final added = await current.add(
              bytes,
              item.name,
              pdf: isPdf,
              sourceKind: item.source,
              clientHint: _captureHint(),
            );
            // Acknowledge ONLY after durable SQLite + private file commit.
            await _intake.acknowledge(item.id);
            if (added.fresh) {
              imported++;
            } else {
              duplicates++;
            }
          } on FormatException catch (e) {
            errors.add(tr('{0}: {1}', [item.name, e.message]));
            await _intake.acknowledge(item.id);
          } catch (_) {
            // Keep staged file intact for automatic retry after transient I/O error.
            errors.add(
              tr('Could not stage {0}. Will retry automatically.', [item.name]),
            );
          }
        }
        await refresh();
        if (imported > 0) {
          await processPending();
          if (current.remote != null) {
            status(() => tr('Syncing shared documents'));
            await syncDesk();
          }
        }
        if (announce && mounted) {
          final parts = <String>[
            if (imported > 0) tr('Documents received: {0}', [imported]),
            if (duplicates > 0)
              tr('Duplicate documents skipped: {0}', [duplicates]),
            if (errors.isNotEmpty) errors.join(tr('; ')),
          ];
          if (parts.isNotEmpty) notice(parts.join(tr(', ')));
        }
      } while (_pendingIntakeDrain && mounted && book == current);
    } finally {
      _drainingIntake = false;
      if (didSetBusy && mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<XFile?> _pickCameraPhoto() {
    if (widget.cameraPicker != null) return widget.cameraPicker!();
    return picker.pickImage(
      source: ImageSource.camera,
      maxWidth: 2600,
      maxHeight: 2600,
      imageQuality: 94,
      requestFullMetadata: false,
      preferredCameraDevice: CameraDevice.rear,
    );
  }

  Future<List<XFile>> _pickGalleryPhotos() {
    if (widget.galleryPicker != null) return widget.galleryPicker!();
    return picker.pickMultiImage(
      maxWidth: 2600,
      maxHeight: 2600,
      imageQuality: 94,
      requestFullMetadata: false,
    );
  }

  Future<List<XFile>> _pickReceiptFiles() {
    if (widget.filePicker != null) return widget.filePicker!();
    return openFiles(
      acceptedTypeGroups: [
        XTypeGroup(
          label: tr('Documents (PDF / images)'),
          extensions: ['pdf', 'png', 'jpg', 'jpeg', 'webp', 'heic'],
          mimeTypes: [
            'application/pdf',
            'image/png',
            'image/jpeg',
            'image/webp',
            'image/heic',
          ],
          uniformTypeIdentifiers: [
            'com.adobe.pdf',
            'public.png',
            'public.jpeg',
            'org.webmproject.webp',
            'public.heic',
            'public.image',
          ],
        ),
      ],
    );
  }

  Future<void> captureCamera({bool continueBurst = false}) async {
    if (busy || book == null) return;
    setState(() {
      busy = true;
      progress = () => tr('Opening camera');
    });
    try {
      final file = await _pickCameraPhoto();
      if (file == null) {
        // Cancellation preserves all previously captured receipts and edits.
        return;
      }
      status(() => tr('Saving photo'));
      final added = await addFile(file, pdf: false, sourceKind: 'camera');
      await refresh();
      await processPending();
      if (book?.remote != null) {
        status(() => tr('Sending to shared workspace'));
        await syncDesk();
      }
      if (!mounted) return;
      if (!added.fresh) {
        notice(tr('This document is already in the inbox'));
        return;
      }
      setState(() {
        if (!continueBurst) _burstBillIds.clear();
        _burstBillIds.add(added.id);
      });
    } on PlatformException catch (e) {
      notice(
        e.code.contains('denied') || e.code.contains('restricted')
            ? tr('Camera access denied. Allow access in system settings.')
            : tr(
                'Could not open the camera. Check permissions or import from Photos.',
              ),
      );
    } catch (e) {
      notice(errorText(e));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<void> capture(String source) async {
    if (busy || book == null) return;
    if (source == 'camera') {
      await captureCamera();
      return;
    }
    setState(() {
      busy = true;
      progress = () => tr('Preparing import');
    });
    final ids = <int>[];
    var duplicates = 0;
    final errors = <String>[];
    try {
      if (source == 'sample') {
        for (final (asset, name, pdf) in [
          ('assets/samples/freight.png', '运输服务 · 模拟账单.png', false),
          ('assets/samples/office.pdf', '办公采购 · 模拟账单.pdf', true),
        ]) {
          final contents = await rootBundle.load(asset);
          final added = await book!.add(
            contents.buffer.asUint8List(
              contents.offsetInBytes,
              contents.lengthInBytes,
            ),
            name,
            pdf: pdf,
            sourceKind: 'sample',
            clientHint: _captureHint(),
          );
          ids.add(added.id);
          if (!added.fresh) duplicates++;
        }
      } else {
        final files = source == 'gallery'
            ? await _pickGalleryPhotos()
            : await _pickReceiptFiles();
        for (final f in files) {
          try {
            final added = await addFile(
              f,
              pdf: source == 'pdf',
              sourceKind: source == 'gallery' ? 'gallery' : 'file',
            );
            ids.add(added.id);
            if (!added.fresh) duplicates++;
          } catch (e) {
            errors.add(tr('{0}: {1}', [f.name, errorText(e)]));
          }
        }
      }
      if (ids.isEmpty && errors.isEmpty) return;
      await refresh();
      await processPending();
      if (book?.remote != null) {
        status(() => tr('Sending to shared workspace'));
        await syncDesk();
      }
      if (!mounted) return;
      if (errors.isNotEmpty) {
        notice(errors.join(tr('; ')));
      } else if (duplicates > 0) {
        notice(tr('Identical files skipped: {0}', [duplicates]));
      }
      if (ids.length == 1 && mounted) {
        final bill = await book!.byId(ids.single);
        await openReview(bill);
      }
    } on PlatformException catch (e) {
      notice(
        e.code.contains('denied') || e.code.contains('restricted')
            ? tr(
                'Cannot access photos or files. Allow access in system settings.',
              )
            : tr('Could not open photos or files. Check system permissions.'),
      );
    } catch (e) {
      notice(errorText(e));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<void> openReview(Bill bill) async {
    if (!mounted || reviewing || bill.state == 'pending') return;
    reviewing = true;
    final current = book!;
    SaveOutcome? outcome;
    try {
      await current.ensureOriginal(bill);
      final latest = await current.byId(bill.id);
      if (!mounted || book != current) return;
      outcome = await Navigator.push<SaveOutcome>(
        context,
        MaterialPageRoute<SaveOutcome>(
          builder: (_) => ReviewPage(
            book: current,
            bill: latest,
            catalog: _catalog.clients,
            catalogPresence: _catalog.presence,
          ),
        ),
      );
    } catch (e) {
      notice(errorText(e));
    } finally {
      reviewing = false;
      if (mounted) {
        await refresh();
        await syncDesk();
        if (outcome != null && outcome.approved) {
          if (outcome.standaloneLocal) {
            notice(tr('Review confirmed on this device (local record only)'));
          } else if (outcome.operatorRecorded &&
              outcome.approvedBy.isNotEmpty) {
            notice(tr('Review confirmed · {0}', [outcome.approvedBy]));
          } else {
            notice(
              tr(
                'Review confirmed (this workspace version does not record reviewer identity)',
              ),
            );
          }
        }
      }
    }
  }

  Future<void> syncDesk({bool announce = false}) async {
    final current = book;
    if (current == null || current.remote == null) return;
    try {
      await current.sync(
        onIdentityUpdated: (updatedClient) async {
          await home?.remember(updatedClient);
          if (mounted) setState(() {});
        },
      );
      if (!mounted || current != book) return;
      if (syncFailure != null) setState(() => syncFailure = null);
      if (announce) notice(tr('Synced with workspace'));
    } catch (e) {
      if (mounted && current == book) setState(() => syncFailure = e);
    } finally {
      if (mounted && book == current) await refresh();
    }
  }

  Future<void> connectDesk() async {
    if (busy || home == null || pairingOpen) return;
    final fromBrowser = browserPairRequested;
    setState(() {
      browserPairRequested = false;
      pairingOpen = true;
      busy = true;
    });
    try {
      final client = await showDialog<DeskClient>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PairWorkspaceDialog(fromBrowser: fromBrowser),
      );
      if (client == null) return;
      final next = await Ledger.open(remote: client);
      await home!.remember(client);
      if (!mounted) return;
      setState(() {
        book = next;
        tab = 0;
        bills = [];
        syncFailure = null;
        _burstBillIds.clear();
        progress = () => tr('Loading shared inbox');
      });
      await refresh();
      await syncDesk();
    } catch (e) {
      notice(errorText(e));
    } finally {
      if (mounted) {
        setState(() {
          pairingOpen = false;
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<void> selectLocal() async {
    if (home == null || book?.remote == null) return;
    final list = (await home!.all())
        .where((b) => b.state != 'pending')
        .toList();
    if (!mounted) return;
    if (list.isEmpty) {
      notice(tr('No local documents to submit'));
      return;
    }
    final selected = await showDialog<List<Bill>>(
      context: context,
      builder: (_) => _BatchLocalSubmitDialog(bills: list),
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    setState(() {
      busy = true;
      progress = () => tr('Submitting {0} local documents', [selected.length]);
    });
    try {
      final copied = await book!.copyBatchFrom(home!, selected);
      await refresh();
      await syncDesk();
      if (mounted) {
        notice(
          copied > 0
              ? tr('Local documents added to the shared inbox: {0}', [copied])
              : tr('All selected documents are already in the shared inbox'),
        );
      }
    } catch (e) {
      notice(errorText(e));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  Future<void> configureLocalLabel() async {
    if (home == null) return;
    final current = await home!.localOperatorLabel();
    if (!mounted) return;
    final controller = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Reviewer name (this device only)')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                'This name is a note in the offline ledger. It does not verify workspace membership.',
              ),
              style: metaStyle,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: InputDecoration(
                labelText: tr('Local name (optional)'),
                hintText: tr('Example: Alex, accountant (local)'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return;
    await home!.setLocalOperatorLabel(result);
    if (mounted) notice(tr('Local reviewer name updated'));
  }

  Future<void> menu(String action) async {
    switch (action) {
      case 'sync':
        await syncDesk(announce: true);
      case 'pair':
        await connectDesk();
      case 'copy':
        await selectLocal();
      case 'local_label':
        await configureLocalLabel();
      case 'home':
        await home!.remember(null);
        if (!mounted) return;
        setState(() {
          book = home;
          bills = [];
          tab = 0;
          syncFailure = null;
          _burstBillIds.clear();
        });
        await refresh();
      default:
        await capture(action);
    }
  }

  Future<void> export(BuildContext anchor) async {
    if (busy || book == null) return;
    final box = anchor.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero) & box.size;
    setState(() {
      busy = true;
      progress = () => tr('Creating Excel file');
    });
    try {
      if (book!.remote != null) await book!.sync();
      final file = await book!.exportReviewed();
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile(
              file.path,
              mimeType:
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ),
          ],
          sharePositionOrigin: origin,
          title: tr('Export reviewed bills'),
        ),
      );
    } catch (e) {
      notice(errorText(e));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context);
    if (browserPairRequested &&
        !busy &&
        !reviewing &&
        book != null &&
        ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            browserPairRequested &&
            !reviewing &&
            ModalRoute.isCurrentOf(context) == true) {
          unawaited(connectDesk());
        }
      });
    }
    final approved = bills.where((b) => b.approved).toList();
    final inbox = tab == 0;
    final tabBills = inbox
        ? bills.where((b) => !b.approved).toList()
        : approved;
    final billFilter = _billFilter();
    final visible = tabBills.where((bill) {
      final kind = bill.fields['invoice_kind']?.trim() ?? '';
      final matchLabel =
          billFilter.invoiceKind.isNotEmpty &&
          invoiceKindLabel(kind).toLowerCase() ==
              billFilter.invoiceKind.toLowerCase();
      final fields = matchLabel
          ? {...bill.fields, 'invoice_kind': billFilter.invoiceKind}
          : bill.fields;
      if (!docFieldsMatchFilter(fields, billFilter)) return false;
      if (searchQuery.trim().isEmpty) return true;
      return matchesBillSearch(bill, searchQuery);
    }).toList();
    final needsClientFix = bills
        .where((bill) => bill.classification?.needsExplicitResolution == true)
        .length;
    final totals = totalsByCurrency(approved.map((bill) => bill.fields));
    final shared = book?.remote != null;
    final remoteClient = book?.remote;
    final pendingSyncCount = shared
        ? bills
              .where(
                (b) => b.remoteId == null && (b.syncPending || b.syncSending),
              )
              .length
        : 0;
    final failedSyncCount = shared
        ? bills.where((b) => b.remoteId == null && b.syncFailed).length
        : 0;

    final headingDetail = searchQuery.trim().isEmpty && billFilter.isBlank
        ? tr('Documents: {0}', [visible.length])
        : tr('Matched {0} of {1}', [visible.length, tabBills.length]);

    final workspaceAction = shared
        ? tr('Shared workspace')
        : tr('Connect to workbench');
    final compact =
        MediaQuery.sizeOf(context).width < (locale == english ? 430 : 335) ||
        MediaQuery.textScalerOf(context).scale(15) > 18;
    final connect = busy
        ? null
        : (shared ? () => syncDesk(announce: true) : connectDesk);
    final workspaceIcon = shared ? Icons.sync : Icons.devices_outlined;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Image.asset(
              'assets/brand/ledger-mark.png',
              width: 26,
              height: 26,
              excludeFromSemantics: true,
            ),
            const SizedBox(width: 9),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tr('Billdesk'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    letterSpacing: .8,
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          const LanguagePicker(),
          if (compact)
            IconButton(
              tooltip: workspaceAction,
              onPressed: connect,
              icon: Icon(workspaceIcon),
            )
          else
            TextButton.icon(
              onPressed: connect,
              icon: Icon(workspaceIcon, size: 17),
              label: Text(workspaceAction),
            ),
          PopupMenuButton<String>(
            tooltip: tr('More actions'),
            enabled: !busy,
            icon: const Icon(Icons.more_horiz),
            onSelected: menu,
            itemBuilder: (_) => [
              if (shared) ...[
                PopupMenuItem(value: 'sync', child: Text(tr('Sync now'))),
                PopupMenuItem(
                  value: 'pair',
                  child: Text(tr('Connect to another workspace')),
                ),
                PopupMenuItem(
                  value: 'copy',
                  child: Text(tr('Submit local documents')),
                ),
                PopupMenuItem(
                  value: 'home',
                  child: Text(tr('Return to local inbox')),
                ),
              ] else
                PopupMenuItem(
                  value: 'local_label',
                  child: Text(tr('Local reviewer name')),
                ),
              PopupMenuItem(
                value: 'sample',
                child: Text(tr('Load two sample bills')),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: launchFailure != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        tr('Could not open the local workspace: {0}', [
                          launchFailure,
                        ]),
                      ),
                      TextButton(
                        onPressed: busy ? null : _start,
                        child: Text(tr('Retry')),
                      ),
                    ],
                  ),
                ),
              )
            : ListView.builder(
                key: PageStorageKey(inbox ? 'inbox' : 'ledger'),
                padding: const EdgeInsets.fromLTRB(16, 5, 16, 28),
                itemCount: 1 + (visible.isEmpty ? 1 : visible.length),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (inbox)
                          _CaptureSheet(
                            shared: shared,
                            operatorEmail: remoteClient?.operatorEmail ?? '',
                            operatorVerified:
                                remoteClient?.operatorVerified ?? false,
                            catalog: _catalog,
                            selectedClientId: _scanClientId,
                            onClient: busy ? null : _chooseScanClient,
                            camera: busy ? null : () => captureCamera(),
                            gallery: busy ? null : () => capture('gallery'),
                            files: busy ? null : () => capture('file'),
                          )
                        else
                          _BalanceSheet(
                            totals: totals,
                            onExport: busy || approved.isEmpty ? null : export,
                          ),
                        if (inbox && _burstBillIds.isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(top: 10),
                            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                            decoration: const BoxDecoration(
                              color: paper,
                              border: Border(
                                left: BorderSide(color: actionInk, width: 3),
                              ),
                            ),
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Text(
                                  tr('Photos this session: {0}', [
                                    _burstBillIds.length,
                                  ]),
                                  style: const TextStyle(
                                    color: ink,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                FilledButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () =>
                                            captureCamera(continueBurst: true),
                                  icon: const Icon(
                                    Icons.add_a_photo_outlined,
                                    size: 17,
                                  ),
                                  label: Text(tr('Take another')),
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(48, 40),
                                    textStyle: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => setState(
                                          () => _burstBillIds.clear(),
                                        ),
                                  child: Text(tr('Done')),
                                ),
                              ],
                            ),
                          ),
                        if (needsClientFix > 0)
                          Container(
                            key: const Key('client-correction-banner'),
                            margin: const EdgeInsets.only(top: 10),
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                            decoration: const BoxDecoration(
                              color: paper,
                              border: Border(
                                left: BorderSide(color: orange, width: 3),
                              ),
                            ),
                            child: Text(
                              tr(
                                'Company confirmation needed for {0} documents. Open each for review, select the company and check the confirmation box.',
                                [needsClientFix],
                              ),
                              style: metaStyle,
                            ),
                          ),
                        if (shared &&
                            (pendingSyncCount > 0 ||
                                failedSyncCount > 0 ||
                                syncFailure != null))
                          Container(
                            margin: const EdgeInsets.only(top: 10),
                            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                            decoration: BoxDecoration(
                              color: paper,
                              border: Border(
                                left: BorderSide(
                                  color:
                                      failedSyncCount > 0 || syncFailure != null
                                      ? orange
                                      : actionInk,
                                  width: 3,
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  failedSyncCount > 0 || syncFailure != null
                                      ? Icons.sync_problem
                                      : Icons.cloud_upload_outlined,
                                  size: 18,
                                  color:
                                      failedSyncCount > 0 || syncFailure != null
                                      ? orange
                                      : ink,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    [
                                      if (pendingSyncCount > 0)
                                        tr('Queued: {0}', [pendingSyncCount]),
                                      if (failedSyncCount > 0)
                                        tr('Failed to send: {0}', [
                                          failedSyncCount,
                                        ]),
                                      if (syncFailure != null)
                                        errorText(syncFailure!),
                                    ].join(' · '),
                                    style: metaStyle,
                                  ),
                                ),
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => syncDesk(announce: true),
                                  child: Text(tr('Retry')),
                                ),
                              ],
                            ),
                          ),
                        if (busy && progress != null) ...[
                          const SizedBox(height: 12),
                          const LinearProgressIndicator(minHeight: 2),
                          const SizedBox(height: 4),
                          Semantics(
                            liveRegion: true,
                            child: Text(progress!(), style: metaStyle),
                          ),
                        ],
                        const SizedBox(height: 14),
                        _SearchStrip(
                          controller: searchController,
                          query: searchQuery,
                          onChanged: (value) =>
                              setState(() => searchQuery = value),
                          onClear: () {
                            searchController.clear();
                            setState(() => searchQuery = '');
                          },
                        ),
                        _MobileFilters(
                          open: filtersOpen,
                          onToggle: () =>
                              setState(() => filtersOpen = !filtersOpen),
                          clientId: filterClientId,
                          direction: filterDirection,
                          category: filterCategory,
                          clients: _catalog.clients,
                          kind: filterKind,
                          tag: filterTag,
                          onClient: (value) =>
                              setState(() => filterClientId = value),
                          onDirection: (value) =>
                              setState(() => filterDirection = value),
                          onCategory: (value) =>
                              setState(() => filterCategory = value),
                          onEdited: () => setState(() {}),
                        ),
                        SheetHeading(
                          inbox
                              ? tr('Pending documents')
                              : tr('Ledger entries'),
                          headingDetail,
                        ),
                      ],
                    );
                  }
                  if (visible.isEmpty) {
                    final searching =
                        searchQuery.trim().isNotEmpty || !billFilter.isBlank;
                    return ColoredBox(
                      color: paper,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              searching
                                  ? tr('No documents match “{0}”', [
                                      searchQuery.trim(),
                                    ])
                                  : (inbox
                                        ? tr('No documents to review')
                                        : tr('No ledger entries yet')),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (searching)
                              TextButton(
                                onPressed: () {
                                  searchController.clear();
                                  setState(() => searchQuery = '');
                                },
                                child: Text(tr('Clear search')),
                              )
                            else if (inbox)
                              TextButton.icon(
                                onPressed: busy
                                    ? null
                                    : () => capture('sample'),
                                icon: const Icon(
                                  Icons.file_copy_outlined,
                                  size: 17,
                                ),
                                label: Text(tr('Try sample bills')),
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Text(
                                  tr(
                                    'Documents appear here once you confirm the review.',
                                  ),
                                  style: metaStyle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  }
                  final bill = visible[index - 1];
                  return _BillRow(
                    bill: bill,
                    shared: shared,
                    onTap: busy || bill.state == 'pending'
                        ? null
                        : () => openReview(bill),
                  );
                },
              ),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(
          color: paper,
          border: Border(top: BorderSide(color: hairline)),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: 1),
          child: NavigationBar(
            height: 60,
            backgroundColor: paper,
            elevation: 0,
            indicatorColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            labelTextStyle: WidgetStateProperty.resolveWith(
              (states) => TextStyle(
                fontSize: 12,
                color: states.contains(WidgetState.selected)
                    ? ink
                    : secondaryInk,
                fontWeight: states.contains(WidgetState.selected)
                    ? FontWeight.w700
                    : FontWeight.w400,
              ),
            ),
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: [
              NavigationDestination(
                icon: const Icon(Icons.inbox_outlined),
                selectedIcon: const Icon(Icons.inbox),
                label: tr('Inbox'),
              ),
              NavigationDestination(
                icon: const Icon(Icons.menu_book_outlined),
                selectedIcon: const Icon(Icons.menu_book),
                label: tr('My ledger'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchStrip extends StatelessWidget {
  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const _SearchStrip({
    required this.controller,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) => Container(
    color: paper,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Semantics(
      label: tr('Search documents'),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          border: InputBorder.none,
          icon: const Icon(Icons.search, size: 19, color: secondaryInk),
          hintText: tr('Search supplier, document number or filename'),
          hintStyle: metaStyle,
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  tooltip: tr('Clear search'),
                  onPressed: onClear,
                  icon: const Icon(Icons.close, size: 18),
                ),
        ),
      ),
    ),
  );
}

class _ScanClientPicker extends StatelessWidget {
  final bool shared;
  final ClientCatalogSnapshot catalog;
  final int? selectedClientId;
  final ValueChanged<int?>? onClient;

  const _ScanClientPicker({
    required this.shared,
    required this.catalog,
    required this.selectedClientId,
    required this.onClient,
  });

  @override
  Widget build(BuildContext context) {
    if (!shared) {
      return Text(
        tr(
          'The company directory is unavailable without a workspace. Photos are still saved on this device.',
        ),
        key: const Key('phone-catalog-local'),
        style: metaStyle,
      );
    }
    if (catalog.presence == ClientCatalogPresence.absent) {
      return Text(
        tr(
          'This workspace has no company directory. Photos are still saved on this device.',
        ),
        key: const Key('phone-catalog-absent'),
        style: metaStyle,
      );
    }
    if (catalog.presence == ClientCatalogPresence.unknown) {
      return Text(
        tr(
          'Company directory not synced yet. You can still take photos offline or without a workspace.',
        ),
        key: const Key('phone-catalog-unknown'),
        style: metaStyle,
      );
    }
    final selected =
        catalog.clients.any((client) => client.id == selectedClientId)
        ? selectedClientId!
        : -1;
    return DropdownButtonHideUnderline(
      child: DropdownButton<int>(
        key: const Key('phone-client-field'),
        isExpanded: true,
        value: selected,
        items: [
          DropdownMenuItem<int>(
            value: -1,
            child: Text(tr('No company selected')),
          ),
          for (final client in catalog.clients)
            DropdownMenuItem(
              value: client.id,
              child: Text(
                client.name.isEmpty
                    ? tr('Company {0}', [client.id])
                    : client.name,
              ),
            ),
        ],
        onChanged: onClient == null
            ? null
            : (value) => onClient!(value == null || value < 0 ? null : value),
      ),
    );
  }
}

class _MobileFilters extends StatelessWidget {
  final bool open;
  final VoidCallback onToggle;
  final String clientId;
  final String direction;
  final String category;
  final List<LedgerClient> clients;
  final TextEditingController kind;
  final TextEditingController tag;
  final ValueChanged<String> onClient;
  final ValueChanged<String> onDirection;
  final ValueChanged<String> onCategory;
  final VoidCallback onEdited;

  const _MobileFilters({
    required this.open,
    required this.onToggle,
    required this.clientId,
    required this.direction,
    required this.category,
    required this.clients,
    required this.kind,
    required this.tag,
    required this.onClient,
    required this.onDirection,
    required this.onCategory,
    required this.onEdited,
  });

  @override
  Widget build(BuildContext context) {
    final clientValue = clients.any((client) => '${client.id}' == clientId)
        ? clientId
        : '';
    return ColoredBox(
      color: paper,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('mobile-filter-toggle'),
              onPressed: onToggle,
              child: Text(open ? tr('Hide filters') : tr('Filters')),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                children: [
                  DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const Key('mobile-filter-client'),
                      isExpanded: true,
                      value: clientValue,
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(tr('Any company')),
                        ),
                        for (final client in clients)
                          DropdownMenuItem(
                            value: '${client.id}',
                            child: Text(
                              client.name.isEmpty
                                  ? tr('Company {0}', [client.id])
                                  : client.name,
                            ),
                          ),
                      ],
                      onChanged: (value) => onClient(value ?? ''),
                    ),
                  ),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const Key('mobile-filter-direction'),
                      isExpanded: true,
                      value: (direction == 'purchase' || direction == 'sale')
                          ? direction
                          : '',
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(tr('All directions')),
                        ),
                        DropdownMenuItem(
                          value: 'purchase',
                          child: Text(tr('Purchase')),
                        ),
                        DropdownMenuItem(
                          value: 'sale',
                          child: Text(tr('Sale')),
                        ),
                      ],
                      onChanged: (value) => onDirection(value ?? ''),
                    ),
                  ),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const Key('mobile-filter-category'),
                      isExpanded: true,
                      value: categories.contains(category) ? category : '',
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(tr('All categories')),
                        ),
                        for (final item in categories)
                          DropdownMenuItem(
                            value: item,
                            child: Text(categoryLabel(item)),
                          ),
                      ],
                      onChanged: (value) => onCategory(value ?? ''),
                    ),
                  ),
                  TextField(
                    key: const Key('mobile-filter-kind'),
                    controller: kind,
                    onChanged: (_) => onEdited(),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Invoice type'),
                    ),
                  ),
                  TextField(
                    key: const Key('mobile-filter-tag'),
                    controller: tag,
                    onChanged: (_) => onEdited(),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Tags'),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _CaptureSheet extends StatelessWidget {
  final VoidCallback? camera, gallery, files;
  final bool shared;
  final String operatorEmail;
  final bool operatorVerified;
  final ClientCatalogSnapshot catalog;
  final int? selectedClientId;
  final ValueChanged<int?>? onClient;
  const _CaptureSheet({
    required this.shared,
    required this.operatorEmail,
    required this.operatorVerified,
    required this.catalog,
    required this.selectedClientId,
    this.onClient,
    this.camera,
    this.gallery,
    this.files,
  });

  @override
  Widget build(BuildContext context) {
    final String subtitle;
    if (!shared) {
      subtitle = tr(
        'Offline recognition · Camera, photos, files and system sharing',
      );
    } else if (operatorVerified && operatorEmail.isNotEmpty) {
      subtitle = tr('Shared workspace · {0}', [operatorEmail]);
    } else {
      subtitle = tr(
        'Shared workspace · No member linked (uploads and drafts available)',
      );
    }
    return Material(
      color: paper,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 17, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        label: tr('Document inbox'),
                        excludeSemantics: true,
                        child: Text(tr('Document\ninbox'), style: titleStyle),
                      ),
                      const SizedBox(height: 9),
                      Text(subtitle, style: metaStyle),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                const Flexible(
                  flex: 4,
                  child: AspectRatio(
                    aspectRatio: 1.32,
                    child: CustomPaint(painter: ReceiptPlate()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _ScanClientPicker(
              shared: shared,
              catalog: catalog,
              selectedClientId: selectedClientId,
              onClient: onClient,
            ),
            const SizedBox(height: 8),
            DeskAction(
              icon: Icons.camera_alt_outlined,
              label: tr('Capture receipt'),
              onPressed: camera,
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: files,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(
                      tr('Import files'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                Container(color: hairline, width: 1, height: 18),
                Expanded(
                  child: TextButton.icon(
                    onPressed: gallery,
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: Text(
                      tr('Select photos'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BalanceSheet extends StatelessWidget {
  final List<CurrencyTotal> totals;
  final ValueChanged<BuildContext>? onExport;
  const _BalanceSheet({required this.totals, this.onExport});

  @override
  Widget build(BuildContext context) {
    final shown = totals.isEmpty ? const [CurrencyTotal('CNY', 0)] : totals;
    final singleCny = shown.length == 1 && shown.first.code == 'CNY';
    final summary = shown
        .map((group) => formatOriginalAmount(group.code, group.amountCents))
        .join(tr(', '));
    return Material(
      color: paper,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(tr('Reviewed ledger'), style: titleStyle),
            ),
            const SizedBox(height: 20),
            Text(
              singleCny
                  ? tr('Total incl. tax · CNY')
                  : tr('Total incl. tax · By currency'),
              style: metaStyle,
            ),
            const SizedBox(height: 3),
            Semantics(
              label: tr('Total including tax {0}', [summary]),
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final group in shown)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        formatOriginalAmount(group.code, group.amountCents),
                        style: figureStyle.copyWith(
                          fontSize: singleCny ? 57 : 36,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Builder(
              builder: (anchor) => DeskAction(
                icon: Icons.file_download_outlined,
                label: tr('Export to Excel'),
                onPressed: onExport == null ? null : () => onExport!(anchor),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BatchLocalSubmitDialog extends StatefulWidget {
  final List<Bill> bills;
  const _BatchLocalSubmitDialog({required this.bills});

  @override
  State<_BatchLocalSubmitDialog> createState() =>
      _BatchLocalSubmitDialogState();
}

class _BatchLocalSubmitDialogState extends State<_BatchLocalSubmitDialog> {
  late final Set<int> selectedIds = widget.bills.map((b) => b.id).toSet();

  @override
  Widget build(BuildContext context) {
    final allSelected = selectedIds.length == widget.bills.length;
    return AlertDialog(
      title: Text(tr('Submit local documents')),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Local documents: {0}', [widget.bills.length]),
                    style: metaStyle,
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (allSelected) {
                        selectedIds.clear();
                      } else {
                        selectedIds.addAll(widget.bills.map((b) => b.id));
                      }
                    });
                  },
                  child: Text(
                    allSelected ? tr('Deselect all') : tr('Select all'),
                  ),
                ),
              ],
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.bills.length,
                itemBuilder: (_, index) {
                  final bill = widget.bills[index];
                  final checked = selectedIds.contains(bill.id);
                  final supplier = bill.fields['supplier'] ?? '';
                  final total = bill.fields['total'] ?? '';
                  return CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: checked,
                    onChanged: (v) {
                      setState(() {
                        if (v == true) {
                          selectedIds.add(bill.id);
                        } else {
                          selectedIds.remove(bill.id);
                        }
                      });
                    },
                    title: Text(
                      supplier.isEmpty ? bill.name : supplier,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        bill.name,
                        if (bill.ocrFailed) tr('Recognition failed'),
                        if (total.isNotEmpty)
                          (cents(total) == null
                              ? total
                              : formatOriginalAmount(
                                  currencyCodeOf(bill.fields),
                                  cents(total)!,
                                )),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: selectedIds.isEmpty
              ? null
              : () => Navigator.pop(
                  context,
                  widget.bills
                      .where((b) => selectedIds.contains(b.id))
                      .toList(),
                ),
          child: Text(tr('Submit selected ({0})', [selectedIds.length])),
        ),
      ],
    );
  }
}

class _BillRow extends StatelessWidget {
  final Bill bill;
  final bool shared;
  final VoidCallback? onTap;
  const _BillRow({required this.bill, required this.shared, this.onTap});

  @override
  Widget build(BuildContext context) {
    final amount = cents(bill.fields['total']);
    final supplier = bill.fields['supplier'] ?? '';
    final date = bill.fields['date'] ?? '';
    final number = bill.fields['number'] ?? '';
    final ocrStatus = switch (bill.state) {
      'pending' => tr('Awaiting recognition'),
      'failed' => tr('Recognition failed · Enter details'),
      'approved' => tr('Reviewed'),
      _ => tr('Pending review'),
    };
    final syncBadge = !shared
        ? ''
        : switch (bill.syncState) {
            'sent' => tr('Synced'),
            'sending' => tr('Sending'),
            'failed' => tr('Send failed'),
            'pending' => tr('Queued'),
            _ => bill.remoteId != null ? tr('Synced') : tr('Queued'),
          };
    final amountText = amount == null
        ? tr('Amount pending')
        : formatOriginalAmount(currencyCodeOf(bill.fields), amount);
    final title = supplier.isEmpty ? bill.name : supplier;
    final amountView = Text(
      amountText,
      style: amount == null ? metaStyle : figureStyle.copyWith(fontSize: 24),
    );
    final meta = [
      bill.isPdf ? 'PDF' : tr('Image'),
      if (date.isNotEmpty) date,
      if (number.isNotEmpty) '#$number',
      if (!bill.approved) ocrStatus,
      if (bill.approved &&
          bill.approvedByVerified &&
          bill.approvedBy.isNotEmpty)
        bill.approvedBy,
    ].join('  ·  ');
    final highlightSync = shared && bill.syncFailed;
    final highlightOcr = bill.ocrFailed;

    return Semantics(
      button: true,
      enabled: onTap != null,
      label: [
        title,
        meta,
        if (syncBadge.isNotEmpty) syncBadge,
        amountText,
      ].join(tr(', ')),
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: paper,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final wrap =
                          MediaQuery.textScalerOf(context).scale(16) > 22 ||
                          constraints.maxWidth < 230 ||
                          amountText.length > 14;
                      final details = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: ink,
                              fontSize: 16,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            meta,
                            style: highlightOcr
                                ? metaStyle.copyWith(
                                    color: orange,
                                    fontWeight: FontWeight.w600,
                                  )
                                : metaStyle,
                          ),
                          if (classificationSummary(
                            fields: bill.fields,
                            classification: bill.classification,
                          ).isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              classificationSummary(
                                fields: bill.fields,
                                classification: bill.classification,
                              ),
                              key: Key('bill-classification-${bill.id}'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  bill
                                          .classification
                                          ?.needsExplicitResolution ==
                                      true
                                  ? metaStyle.copyWith(
                                      color: orange,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : metaStyle,
                            ),
                          ],
                          if (bill.clientHint != null &&
                              bill.remoteId == null) ...[
                            const SizedBox(height: 3),
                            Text(
                              tr('Company hint to send: {0}', [
                                bill.clientHint,
                              ]),
                              key: Key('bill-client-hint-${bill.id}'),
                              style: metaStyle,
                            ),
                          ],
                          if (syncBadge.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              bill.syncFailed && bill.syncError.isNotEmpty
                                  ? '$syncBadge · ${serviceLabel(bill.syncError)}'
                                  : syncBadge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: highlightSync
                                  ? metaStyle.copyWith(
                                      color: orange,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : metaStyle,
                            ),
                          ],
                        ],
                      );
                      if (wrap) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            details,
                            const SizedBox(height: 4),
                            Align(
                              alignment: Alignment.centerRight,
                              child: amountView,
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: details),
                          const SizedBox(width: 12),
                          amountView,
                        ],
                      );
                    },
                  ),
                ),
                rule,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
