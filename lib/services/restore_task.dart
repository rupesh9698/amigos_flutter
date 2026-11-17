import 'package:flutter/foundation.dart';

import 'backup_service.dart';
import 'chat_repository.dart';

/// Where a Google Drive restore currently stands.
class RestoreState {
  final bool running;

  /// What is happening right now, in words.
  final String status;

  /// 0..1 when known (media files), otherwise null.
  final double? progress;

  /// Messages added, once finished.
  final int? added;
  final bool needsPassword;

  /// The password given last time was wrong.
  final bool wrongPassword;
  final String? error;

  const RestoreState({
    this.wrongPassword = false,
    this.running = false,
    this.status = '',
    this.progress,
    this.added,
    this.needsPassword = false,
    this.error,
  });

  bool get finished => !running && added != null;
}

/// A restore that keeps going while the user moves on through the app:
/// started on the sign-up screen, followed by a thin banner on the home
/// screen until it is done.
class RestoreTask {
  RestoreTask._();
  static final RestoreTask instance = RestoreTask._();

  /// Null while nothing has been started.
  final ValueNotifier<RestoreState?> state = ValueNotifier(null);

  /// Name, username and photo saved in the backup, as soon as the backup has
  /// been opened (before the messages are in).
  final ValueNotifier<Map<String, dynamic>?> profile = ValueNotifier(null);

  static final RegExp _count = RegExp(r'(\d+) of (\d+)');

  bool get running => state.value?.running ?? false;

  void dismiss() {
    if (!running) state.value = null;
  }

  /// Restores from the backup kept on this phone (Amigos/Databases).
  Future<void> startFromPhone({String? password}) async {
    if (running) return;
    _fromPhone = true;
    state.value = const RestoreState(running: true, status: 'Restoring…');
    try {
      await ChatRepository.instance.ensureReady();
      final file = await BackupService.instance.phoneBackup();
      if (file == null) throw const FormatException('No backup found');
      final added = await BackupService.instance.restoreBytes(
        await file.readAsBytes(),
        password: password,
        onProfile: (p) => profile.value = p,
      );
      state.value = RestoreState(added: added, progress: 1);
    } on BackupPasswordRequired catch (e) {
      state.value = RestoreState(needsPassword: true, wrongPassword: e.wrong);
    } on FormatException catch (e) {
      state.value = RestoreState(error: e.message);
    } catch (e) {
      debugPrint('phone restore failed: $e');
      state.value = const RestoreState(
        error: 'Could not restore. Check your connection and try again.',
      );
    }
  }

  /// Where the last restore came from (a password retry goes to the same).
  bool _fromPhone = false;
  bool get fromPhone => _fromPhone;

  /// Restores from the connected Google account. Safe to call again with a
  /// [password] after [RestoreState.needsPassword].
  Future<void> start({String? password}) async {
    if (running) return;
    _fromPhone = false;
    state.value = const RestoreState(
      running: true,
      status: 'Looking for your backup…',
    );
    try {
      await ChatRepository.instance.ensureReady();
      final added = await BackupService.instance.restoreFromDrive(
        password: password,
        onProfile: (p) => profile.value = p,
        onStatus: (text) {
          final m = _count.firstMatch(text);
          final total = m == null ? 0 : int.parse(m.group(2)!);
          state.value = RestoreState(
            running: true,
            status: text,
            progress: total > 0 ? int.parse(m!.group(1)!) / total : null,
          );
        },
      );
      state.value = RestoreState(added: added, progress: 1);
    } on BackupPasswordRequired catch (e) {
      state.value = RestoreState(needsPassword: true, wrongPassword: e.wrong);
    } on FormatException catch (e) {
      state.value = RestoreState(error: e.message);
    } catch (e) {
      debugPrint('restore failed: $e');
      state.value = const RestoreState(
        error: 'Could not restore. Check your connection and try again.',
      );
    }
  }
}
