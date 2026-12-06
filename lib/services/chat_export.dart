import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/message_model.dart';
import '../widgets/common/animations.dart';
import 'chat_repository.dart';
import 'user_cache.dart';

/// "Export chat": one conversation as a plain text file (plus, if wanted,
/// the photos, videos and documents kept on this phone), handed to the
/// share sheet. Made on the phone from the local history; nothing goes to
/// the server.
Future<void> exportChat(
  BuildContext context, {
  required String convId,
  required String title,
}) async {
  final withMedia = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              'Export chat'.tr,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
            subtitle: Text(
              'Messages are saved as a text file you can share or keep.'.tr,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.text_snippet_outlined),
            title: Text('Without media'.tr),
            onTap: () => Navigator.pop(sheet, false),
          ),
          ListTile(
            leading: const Icon(Icons.perm_media_outlined),
            title: Text('Include media'.tr),
            subtitle: Text('Up to the latest 100 files on this phone'.tr),
            onTap: () => Navigator.pop(sheet, true),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (withMedia == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(content: Text('Preparing file…'.tr)));
  try {
    final export = await ChatExport.build(
      convId: convId,
      title: title,
      withMedia: withMedia,
    );
    messenger.hideCurrentSnackBar();
    if (export == null) {
      if (context.mounted) {
        showAppSnack(context, 'There are no messages to export yet'.tr);
      }
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile(export.text.path),
          for (final f in export.media) XFile(f.path),
        ],
        subject: '${'Amigos chat with'.tr} $title',
      ),
    );
  } catch (e) {
    debugPrint('export chat: $e');
    messenger.hideCurrentSnackBar();
    if (context.mounted) {
      showAppSnack(context, 'Could not export this chat'.tr, error: true);
    }
  }
}

class ChatExport {
  ChatExport._();

  /// Most media files attached to one export (the share sheet and most apps
  /// choke on more).
  static const int maxMedia = 100;

  static Future<({File text, List<File> media})?> build({
    required String convId,
    required String title,
    required bool withMedia,
  }) async {
    final repo = ChatRepository.instance;
    final newestFirst = await repo.page(convId, limit: 1000000);
    final messages = newestFirst.reversed
        .where((m) => !m.isDeleted && !m.isUndecryptable)
        .toList();
    if (messages.isEmpty) return null;

    // Names as they are now (the file is read by people, not the app).
    final names = <String, String>{};
    for (final uid in messages.map((m) => m.senderId).toSet()) {
      final user =
          UserCache.instance.peek(uid) ?? await UserCache.instance.get(uid);
      names[uid] = (user?.name.isNotEmpty ?? false) ? user!.name : 'Unknown'.tr;
    }

    // The latest files only, if there are more than [maxMedia].
    final attach = <String, File>{};
    if (withMedia) {
      for (final m in newestFirst) {
        if (attach.length >= maxMedia) break;
        if (m.isDeleted || m.extra['vo'] == true) continue;
        final path = repo.localFilePath(m);
        if (path != null && File(path).existsSync()) attach[m.id] = File(path);
      }
    }

    final stamp = DateFormat('dd/MM/yy, h:mm a');
    final out = StringBuffer()
      ..writeln('${'Amigos chat with'.tr} $title')
      ..writeln(
        '${'Exported on'.tr} ${DateFormat('d MMM yyyy, h:mm a').format(DateTime.now())}',
      )
      ..writeln();
    for (final m in messages) {
      out.writeln(
        '[${stamp.format(m.timestamp)}] ${names[m.senderId]}: ${_line(m, attach[m.id])}',
      );
    }

    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'chat_export'),
    );
    if (dir.existsSync()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final safe = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
    final file = File(
      p.join(dir.path, 'Amigos chat with ${safe.isEmpty ? 'chat' : safe}.txt'),
    );
    await file.writeAsString(out.toString(), flush: true);
    return (text: file, media: attach.values.toList());
  }

  static String _line(MessageModel m, File? attached) {
    final edited = m.isEdited ? ' (${'edited'.tr})' : '';
    String media(String label) {
      final caption = m.content.trim();
      final file = attached == null
          ? '<${'Media omitted'.tr}>'
          : '<${'attached'.tr}: ${p.basename(attached.path)}>';
      return caption.isEmpty || caption == label ? file : '$file $caption';
    }

    if (m.extra['vo'] == true) return '<${'View once message'.tr}>';
    switch (m.type) {
      case MessageType.text:
        return '${m.content}$edited';
      case MessageType.image:
        return media('Photo');
      case MessageType.video:
        return media('Video');
      case MessageType.gif:
        return media('GIF');
      case MessageType.sticker:
        return media('Sticker');
      case MessageType.audio:
        return attached == null
            ? '<${'Voice message omitted'.tr}>'
            : '<${'attached'.tr}: ${p.basename(attached.path)}>';
      case MessageType.file:
        final name = (m.extra['name'] ?? 'Document').toString();
        return attached == null
            ? '$name <${'Media omitted'.tr}>'
            : '<${'attached'.tr}: ${p.basename(attached.path)}> $name';
      case MessageType.location:
        final lat = (m.extra['lat'] as num?)?.toDouble();
        final lng = (m.extra['lng'] as num?)?.toDouble();
        final label = m.extra['live'] == true
            ? 'Live location'.tr
            : 'Location'.tr;
        return lat == null || lng == null
            ? label
            : '$label: https://maps.google.com/?q=$lat,$lng';
      case MessageType.contact:
        final phone = (m.extra['phone'] ?? '').toString();
        return '${'Contact'.tr}: ${m.extra['name'] ?? ''} $phone'.trim();
      case MessageType.poll:
        if (m.isChecklist) {
          final done = m.checklistDone;
          return [
            '${'CHECKLIST'.tr}: ${m.extra['q'] ?? ''}',
            for (final item in m.checklistItems)
              '- [${done.containsKey(item.key) ? 'x' : ' '}] ${item.text}',
          ].join('\n');
        }
        final options = List<String>.from(m.extra['o'] ?? const []);
        return [
          '${'POLL'.tr}: ${m.extra['q'] ?? ''}',
          for (var i = 0; i < options.length; i++)
            '- ${options[i]} (${m.votes.values.where((v) => v.contains(i)).length})',
        ].join('\n');
    }
  }
}
