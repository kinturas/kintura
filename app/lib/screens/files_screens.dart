import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../common.dart';
import '../session.dart';

Future<void> _pickAndUpload(
  BuildContext context,
  String kind,
  FileType type,
) async {
  final session = SessionScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final files = await FilePicker.pickFiles(type: type);
  for (final file in files) {
    final length = file.lengthSync() ?? await file.length();
    if (length != null && length > maxUploadBytes) {
      messenger.showSnackBar(
        SnackBar(content: Text('${file.name} ist größer als 25 MB.')),
      );
      continue;
    }
    try {
      await session.api.upload(
        '${session.familyPath}/files?kind=$kind',
        file.name,
        await file.readAsBytes(),
      );
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('${file.name}: ${e.message}')));
    }
  }
}

/// Downloads through a short-lived link in the system browser.
Future<void> _download(BuildContext context, String fileId) => guarded(context, () async {
  final session = SessionScope.of(context);
  final result = await session.api.post('${session.familyPath}/files/$fileId/link');
  await launchUrl(
    Uri.parse(result['url'] as String),
    mode: LaunchMode.externalApplication,
  );
});

class DocumentsScreen extends StatefulWidget {
  const DocumentsScreen({super.key});

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  final _view = GlobalKey<AsyncViewState<List<dynamic>>>();

  Future<void> _delete(Map<String, dynamic> file) async {
    final session = SessionScope.of(context);
    if (!await confirm(context, '„${file['name']}“ löschen?') || !mounted) return;
    await guarded(
      context,
      () => session.api.delete('${session.familyPath}/files/${file['id']}'),
    );
    _view.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Dokumente')),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Dokument hochladen',
        onPressed: () async {
          await _pickAndUpload(context, 'document', FileType.any);
          _view.currentState?.reload();
        },
        child: const Icon(Icons.upload_file),
      ),
      body: AsyncView<List<dynamic>>(
        key: _view,
        load: () async =>
            await session.api.get('${session.familyPath}/files?kind=document') as List,
        builder: (context, files) {
          if (files.isEmpty) {
            return const EmptyHint(
              icon: Icons.folder_outlined,
              text: 'Noch keine Dokumente hochgeladen.',
            );
          }
          return ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              for (final file in files.cast<Map<String, dynamic>>())
                ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: Text(file['name'] as String),
                  subtitle: Text(
                    '${formatFileSize(file['size'] as num)} ·${file['uploaded_by_name']} · '
                    '${dateFormat.format(DateTime.parse(file['created_at'] as String).toLocal())}',
                  ),
                  onTap: () => _download(context, file['id'] as String),
                  trailing: IconButton(
                    tooltip: 'Löschen',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(file),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
