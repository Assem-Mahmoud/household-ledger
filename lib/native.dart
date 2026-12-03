import 'dart:typed_data';

import 'package:flutter/services.dart';

/// Thin wrapper over the Kotlin side (MainActivity.kt).
class Native {
  static const _ch = MethodChannel('ledger/native');

  static Future<Map<String, bool>> permissionStatus() async {
    try {
      final r = await _ch.invokeMapMethod<String, bool>('permissionStatus');
      return r ?? {};
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, bool>> requestPermissions({bool sms = true}) async {
    try {
      final r = await _ch.invokeMapMethod<String, bool>('requestPermissions', {'sms': sms});
      return r ?? {};
    } catch (_) {
      return {};
    }
  }

  static Future<List<Map<String, dynamic>>> readSms(int sinceMillis, {int? untilMillis}) async {
    final r = await _ch.invokeListMethod<dynamic>('readSms', {
      'since': sinceMillis,
      if (untilMillis != null) 'until': untilMillis,
    });
    return (r ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// Opens Gmail (or another mail app) with [content] attached as [fileName]. Returns 'gmail' or 'chooser'.
  static Future<String> emailFile({
    required String content,
    required String fileName,
    required String to,
    required String subject,
    required String body,
  }) async {
    final r = await _ch.invokeMethod<String>('emailFile', {
      'content': content, 'fileName': fileName, 'to': to, 'subject': subject, 'body': body,
    });
    return r ?? 'chooser';
  }

  /// Asks where to keep the automatic backup (Google Drive, a folder…). Returns its address or null.
  static Future<String?> createBackupFile(String name) => _ch.invokeMethod<String>('createBackupFile', {'name': name});

  /// Overwrites the chosen backup file. Returns false when it can't be written (e.g. access was removed).
  static Future<bool> writeUri(String uri, String content) async {
    try {
      return await _ch.invokeMethod<bool>('writeUri', {'uri': uri, 'content': content}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Where a chosen file lives: {'name': file name, 'where': 'Google Drive' | 'Downloads' | …}.
  static Future<Map<String, String>> uriLabel(String uri) async {
    try {
      final r = await _ch.invokeMapMethod<String, String>('uriLabel', {'uri': uri});
      return r ?? {};
    } catch (_) {
      return {};
    }
  }

  /// Opens the share sheet (WhatsApp, email, Drive…) with [content] attached as [fileName].
  static Future<void> shareFile({required String content, required String fileName, required String subject, String body = ''}) =>
      _ch.invokeMethod('shareFile', {'content': content, 'fileName': fileName, 'subject': subject, 'body': body});

  /// Lets the user pick a file (Downloads, Drive, Gmail attachment…) and returns its text, or null if cancelled.
  static Future<String?> pickFileText() => _ch.invokeMethod<String>('pickFile');

  /// A receipt from the camera app ([camera]) or a picked image / PDF: {'mime', 'bytes'}, or null if cancelled.
  /// Throws a PlatformException when there is no camera app or picker.
  static Future<(String, Uint8List)?> receipt({required bool camera}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>(camera ? 'captureReceipt' : 'pickReceipt');
    if (r == null || r['bytes'] == null) return null;
    return (r['mime'] as String? ?? 'image/jpeg', r['bytes'] as Uint8List);
  }

  /// This app's package name and signing-certificate SHA-1 (upper-case hex, no colons).
  static Future<(String, String)> appSignature() async {
    try {
      final r = await _ch.invokeMapMethod<String, String>('appSignature');
      return (r?['package'] ?? '', r?['sha1'] ?? '');
    } catch (_) {
      return ('', '');
    }
  }

  static Future<bool> installedFromPlay() async {
    try {
      return await _ch.invokeMethod<bool>('installedFromPlay') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The App Check debug secret Firebase uses on this phone (null until App Check has started once).
  static Future<String?> appCheckToken(String appId) async {
    try {
      return await _ch.invokeMethod<String>('appCheckToken', {'appId': appId});
    } catch (_) {
      return null;
    }
  }

  static Future<void> seedAppCheckToken(String appId, String token) async {
    try {
      await _ch.invokeMethod('seedAppCheckToken', {'appId': appId, 'token': token});
    } catch (_) {}
  }

  static Future<void> notify(int id, String title, String body) async {
    try {
      await _ch.invokeMethod('notify', {'id': id, 'title': title, 'body': body});
    } catch (_) {}
  }

  static Future<void> scheduleReminder(int hour, int minute) async {
    try {
      await _ch.invokeMethod('scheduleReminder', {'hour': hour, 'minute': minute});
    } catch (_) {}
  }

  static Future<void> cancelReminder() async {
    try {
      await _ch.invokeMethod('cancelReminder');
    } catch (_) {}
  }

  /// Whether the phone has a fingerprint / face unlock set up.
  static Future<bool> biometricAvailable() async {
    try {
      return await _ch.invokeMethod<bool>('biometricAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Shows Android's fingerprint / face prompt. True when the user was recognised.
  static Future<bool> authenticate({required String title, required String subtitle, required String cancel}) async {
    try {
      return await _ch.invokeMethod<bool>('authenticate', {'title': title, 'subtitle': subtitle, 'cancel': cancel}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Plays the short opening sound (media volume, so it is heard in silent mode too).
  static Future<void> playIntro() async {
    try {
      await _ch.invokeMethod('playIntro');
    } catch (_) {}
  }

  /// Language for notifications raised by Android itself (daily reminder, new SMS): 'en' or 'ar'.
  static Future<void> setLang(String lang) async {
    try {
      await _ch.invokeMethod('setLang', {'lang': lang});
    } catch (_) {}
  }

  static Future<void> setPrefText(String key, String value) async {
    try {
      await _ch.invokeMethod('setPref', {'key': key, 'value': value});
    } catch (_) {}
  }

  static Future<void> setPref(String key, bool value) async {
    try {
      await _ch.invokeMethod('setPref', {'key': key, 'value': value});
    } catch (_) {}
  }
}
