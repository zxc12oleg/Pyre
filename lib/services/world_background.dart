import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models/models.dart';
import '../state/app_store.dart';
import 'chat_api.dart';
import 'chat_persona.dart';
import 'lorebook_inject.dart' show collectBoundLorebooks;
import 'world_tick.dart';

/// Both entry points (opening a chat and Android's periodic job) share
/// the same reservation, request and persistence path.
class WorldRunner {
  WorldRunner(this.store, {DateTime Function()? clock, this.request})
    : clock = clock ?? DateTime.now;
  final AppStore store;
  final DateTime Function() clock;
  final Future<String> Function(List<ChatTurn>)? request;
  bool _busy = false;
  int _epoch = 0;
  void cancel() => _epoch++;

  Future<Map<String, String>?> run({
    String? openedId,
    bool Function()? allowed,
  }) async {
    if (_busy || store.loadErrors.isNotEmpty || store.lastPersistFailed) {
      return null;
    }
    final now = clock();
    final chat = pickWorldTickChat(store.chats, now, onlyId: openedId);
    if (chat == null) return null;
    final id = chat.primaryCharacterId!;
    final character = chat.characterSnapshots[id] ?? store.characterById(id);
    final provider = store.chatPrimaryProvider(chat);
    if (character == null || provider == null) {
      return null;
    }
    if (allowed?.call() == false) return null;
    _busy = true;
    final epoch = _epoch;
    try {
      final last = chat.messages.last;
      final event = recordWorldAttempt(chat, now);
      store.touchChat(chat);
      final revision = chat.mtime;
      bool current() =>
          _epoch == epoch &&
          (allowed?.call() ?? true) &&
          !isWorldQuietHour(clock()) &&
          !store.lastPersistFailed &&
          store.chats.contains(chat) &&
          !chat.deleted &&
          chat.modes.livingWorld &&
          chat.mtime == revision &&
          chat.messages.isNotEmpty &&
          identical(chat.messages.last, last) &&
          chat.worldEvents.contains(event) &&
          chat.characterIds.length == 1 &&
          chat.primaryCharacterId == id &&
          store.chatPrimaryProvider(chat)?.id == provider.id;
      await store.flushPersist();
      if (!current()) return null;
      final persona = chatPersonaFor(store, chat);
      final turns = buildWorldTickTurns(
        chat,
        character: character,
        userName: persona?.name ?? 'User',
        persona: persona,
        books: collectBoundLorebooks(
          chat: chat,
          persona: persona,
          lookupBook: store.lorebookById,
          lookupCharacter: store.characterById,
        ),
        now: now,
      );
      final settings = ModelSettings.fromJson(store.modelSettings.toJson());
      // Reasoning models spend tokens before the message; a tight cap returned
      // nothing and still used up the attempt. The instruction keeps it short.
      settings.maxTokens = settings.maxTokens.clamp(2048, 4096);
      final reply =
          await (request?.call(turns) ??
                  completeChatStreamed(
                    provider: provider,
                    settings: settings,
                    messages: turns,
                  ))
              .timeout(const Duration(seconds: 90));
      final result = parseWorldTickReply(reply);
      if (result == null || !current()) return null;
      applyWorldTick(chat, event, result, now: clock());
      store.touchChat(chat);
      await store.flushPersist();
      if (store.lastPersistFailed ||
          _epoch != epoch ||
          isWorldQuietHour(clock()) ||
          !chat.modes.livingWorld ||
          chat.deleted ||
          chat.messages.isEmpty ||
          chat.messages.last.id != event.messageId) {
        return null;
      }
      return {'id': chat.id, 'name': character.name};
    } catch (error) {
      // No automatic retries. A failed request still consumes its reservation.
      debugPrint('World tick skipped: ${error.runtimeType}');
      return null;
    } finally {
      _busy = false;
    }
  }
}

class WorldBackground {
  static const _channel = MethodChannel('pyre/world');
  static WorldRunner? _runner;
  static bool _visible = false;
  static bool _permissionAsked = false;
  static bool? _scheduled;
  static String? _pendingChat;
  static void Function(String)? _navigate;

  static void navigatorReady(void Function(String) navigate) {
    _navigate = navigate;
    final id = _pendingChat;
    _pendingChat = null;
    if (id != null) navigate(id);
  }

  // A cold job boots the normal engine but waits here before UI, sync
  // and update probes. Attaching the activity resumes the same main().
  static Future<void> start(AppStore store) async {
    if (kIsWeb || !Platform.isAndroid) return;
    final runner = _runner = WorldRunner(store);
    final attached = Completer<void>();
    void visibility(bool visible) {
      _visible = visible;
      runner.cancel();
      if (visible && !attached.isCompleted) attached.complete();
    }

    Future<void> schedule() async {
      final enabled = store.chats.any(
        (c) => !c.deleted && c.characterIds.length == 1 && c.modes.livingWorld,
      );
      if (_scheduled == enabled) return;
      _scheduled = enabled;
      try {
        await _channel.invokeMethod<void>('schedule', enabled);
      } on PlatformException {
        _scheduled = null;
      }
    }

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'visible':
          visibility(call.arguments == true);
        case 'cancel':
          runner.cancel();
        case 'tick':
          return runner.run(allowed: () => !_visible);
        case 'open':
          final id = call.arguments as String;
          if (_navigate == null) {
            _pendingChat = id;
          } else {
            _navigate!(id);
          }
      }
      return null;
    });
    try {
      visibility(await _channel.invokeMethod<bool>('ready') ?? true);
    } on MissingPluginException {
      _runner = null;
      return;
    }
    store.addListener(schedule);
    await schedule();
    await attached.future;
  }

  static Future<void> opened(String id, bool Function() allowed) async {
    final runner = _runner;
    if (runner == null || !_visible || !allowed()) return;
    final chat = runner.store.chats.where((c) => c.id == id).firstOrNull;
    if (chat == null ||
        !chat.modes.livingWorld ||
        chat.characterIds.length != 1) {
      return;
    }
    if (!_permissionAsked) {
      _permissionAsked = true;
      try {
        if (await FlutterForegroundTask.checkNotificationPermission() !=
                NotificationPermission.granted &&
            allowed()) {
          await FlutterForegroundTask.requestNotificationPermission();
        }
      } catch (_) {
        // Messages still appear in the chat if notifications are unavailable.
      }
    }
    if (_visible && allowed()) {
      await runner.run(openedId: id, allowed: () => _visible && allowed());
    }
  }
}
