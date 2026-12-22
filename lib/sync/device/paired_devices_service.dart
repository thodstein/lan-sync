/// Сервис сопряжённых устройств «Мои устройства 2.0»: вычисляет deviceId из
/// публичного ключа Ed25519, объединяет записи БД с активными E2EE-соединениями,
/// переименовывает и отвязывает устройства (с отзывом доступа и записью в
/// журнал), запрашивает статус и отправляет команду «Найти устройство».
library;

import 'dart:convert';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import 'device_control_service.dart';

const Object _unset = Object();

/// Представление сопряжённого устройства для UI-хаба «Мои устройства».
class PairedDeviceView {
  const PairedDeviceView({
    required this.device,
    required this.deviceId,
    required this.online,
    this.remoteStatus,
  });

  /// Запись из таблицы `PairedDevices`.
  final PairedDevice device;

  /// Идентификатор устройства (hex из ключа Ed25519); `''`, если ключ повреждён.
  final String deviceId;

  /// Есть ли активное E2EE-соединение с этим устройством.
  final bool online;

  /// Последний полученный удалённый статус (может быть `null`).
  final DeviceStatus? remoteStatus;

  /// Можно ли выполнять сетевые действия с устройством.
  bool get hasValidId => deviceId.isNotEmpty;

  PairedDeviceView copyWith({
    PairedDevice? device,
    String? deviceId,
    bool? online,
    Object? remoteStatus = _unset,
  }) {
    return PairedDeviceView(
      device: device ?? this.device,
      deviceId: deviceId ?? this.deviceId,
      online: online ?? this.online,
      remoteStatus: identical(remoteStatus, _unset)
          ? this.remoteStatus
          : remoteStatus as DeviceStatus?,
    );
  }
}

/// Сервис над [AppDatabase] и [DeviceControlService] без зависимостей от UI.
///
/// Активные соединения и отключение передаются колбэками, чтобы не связывать
/// сервис с движком синхронизации напрямую и упростить тестирование.
class PairedDevicesService {
  PairedDevicesService({
    required this.db,
    Future<List<String>> Function()? activePeerIdsProvider,
    Future<void> Function(String deviceId)? disconnectDevice,
    this.deviceControl,
    DateTime Function()? clock,
  }) : _activePeerIdsProvider = activePeerIdsProvider,
       _disconnectDevice = disconnectDevice,
       _clock = clock ?? DateTime.now;

  /// Максимально допустимая длина имени устройства.
  static const int maxNameLength = 80;

  /// Контейнер локальной БД.
  final AppDatabase db;

  /// Контроллер статуса/команды «Найти устройство» (может отсутствовать).
  final DeviceControlService? deviceControl;

  final Future<List<String>> Function()? _activePeerIdsProvider;
  final Future<void> Function(String deviceId)? _disconnectDevice;
  final DateTime Function() _clock;

  /// Вычисляет deviceId из публичного ключа Ed25519 записи.
  ///
  /// Возвращает `''`, если ключ пустой, повреждён (не base64) или не является
  /// 32-байтовым публичным ключом Ed25519.
  Future<String> deviceIdFor(PairedDevice device) async {
    final raw = device.publicKey.trim();
    if (raw.isEmpty) {
      return '';
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length != 32) {
        return '';
      }
      return CryptoService.deviceIdFromPublicKey(bytes);
    } catch (_) {
      return '';
    }
  }

  /// Загружает сопряжённые устройства с признаком [PairedDeviceView.online].
  ///
  /// [activePeerIds] — идентификаторы устройств с активным E2EE-соединением.
  /// Если набор не передан, используется [_activePeerIdsProvider]; ошибки
  /// провайдера трактуются как отсутствие соединений. Повреждённые ключи не
  /// роняют список: у таких записей `deviceId == ''` и `online == false`.
  Future<List<PairedDeviceView>> listDevices({
    Set<String>? activePeerIds,
  }) async {
    final rows = await db.getPairedDevices();
    Set<String> active;
    if (activePeerIds != null) {
      active = activePeerIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toSet();
    } else {
      active = const <String>{};
      final provider = _activePeerIdsProvider;
      if (provider != null) {
        try {
          final ids = await provider();
          active = ids
              .map((id) => id.trim())
              .where((id) => id.isNotEmpty)
              .toSet();
        } catch (_) {
          active = const <String>{};
        }
      }
    }
    final deviceIds = await Future.wait(rows.map(deviceIdFor));
    final views = <PairedDeviceView>[];
    for (var i = 0; i < rows.length; i++) {
      final deviceId = deviceIds[i];
      views.add(
        PairedDeviceView(
          device: rows[i],
          deviceId: deviceId,
          online: deviceId.isNotEmpty && active.contains(deviceId),
        ),
      );
    }
    return views;
  }

  /// Переименовывает устройство.
  ///
  /// Имя обрезается по краям; пустое или длиннее [maxNameLength] отклоняется.
  /// Возвращает `true`, если имя сохранено.
  Future<bool> rename(int id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > maxNameLength) {
      return false;
    }
    try {
      await db.renamePairedDevice(id, trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Отвязывает устройство: удаляет запись, разрывает активное соединение и
  /// добавляет запись в журнал.
  ///
  /// Возвращает `false`, если устройство с [id] не найдено или операция не
  /// удалась на уровне БД. Ошибка отключения соединения и записи в журнал не
  /// мешает удалению записи устройства.
  Future<bool> unpair(int id) async {
    try {
      final rows = await db.getPairedDevices();
      PairedDevice? device;
      for (final row in rows) {
        if (row.id == id) {
          device = row;
          break;
        }
      }
      if (device == null) {
        return false;
      }
      final deviceId = await deviceIdFor(device);
      await db.deletePairedDevice(id);
      if (deviceId.isNotEmpty) {
        try {
          await _disconnectDevice?.call(deviceId);
        } catch (_) {
          // Соединение могло уже отсутствовать — запись уже удалена.
        }
      }
      try {
        await db.addLog(
          category: 'system',
          fileName: device.name,
          direction: 'local',
          status: SyncLogStatus.success.name,
          message: 'Доступ устройства «${device.name}» отозван.',
          timestamp: _clock(),
        );
      } catch (_) {
        // Журнал не должен препятствовать отвязке устройства.
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Запрашивает удалённый статус устройства по E2EE-каналу.
  ///
  /// Возвращает `null`, если контроллер не задан, идентификатор пуст или
  /// запрос не удался; исключения не пробрасываются.
  Future<DeviceStatus?> fetchStatus(String peerId) async {
    final control = deviceControl;
    final id = peerId.trim();
    if (control == null || id.isEmpty) {
      return null;
    }
    try {
      return await control.fetchRemoteStatus(peerId: id);
    } catch (_) {
      return null;
    }
  }

  /// Отправляет команду «Найти устройство» по E2EE-каналу.
  ///
  /// Возвращает `null`, если контроллер не задан, идентификатор пуст или
  /// вызов завершился ошибкой; исключения не пробрасываются.
  Future<DeviceControlResult?> ring(String peerId) async {
    final control = deviceControl;
    final id = peerId.trim();
    if (control == null || id.isEmpty) {
      return null;
    }
    try {
      return await control.ringRemote(peerId: id);
    } catch (_) {
      return null;
    }
  }

  /// Освобождает ресурсы сервиса (подписок и таймеров сервис не держит).
  void dispose() {}
}
