import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/l10n.dart';

void main() {
  const keys = <String>[
    'Внешние хранилища (WebDAV / S3 / SFTP)',
    'Приватный ключ SSH (PEM)',
    'Пароль SSH',
    'Приватный ключ SSH',
    'Логин SFTP',
    'Парольная фраза приватного ключа',
    'Отпечаток ключа сервера (SHA256:...)',
    'Адрес SFTP-сервера (sftp://...)',
    'Папка на сервере (от домашней папки пользователя)',
    'Укажите отпечаток ключа SFTP-сервера (SHA256:... из known_hosts или ssh-keygen -lf)',
    'Отпечаток ключа SFTP-сервера не совпадает с указанным (SHA256:...) — подключение отклонено, возможна атака MITM',
    'SFTP-сервер доступен; папка для резервных копий будет создана при первой загрузке',
    'Подключение к SFTP установлено',
    'Некорректный отпечаток ключа SFTP-сервера (ожидается SHA256:... в формате OpenSSH)',
  ];

  test('локализация SFTP: подписи и сообщения en/de/es без кириллицы', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');
    for (final key in keys) {
      for (final lang in const <String>['en', 'de', 'es']) {
        final translated = translateRu(key, languageCode: lang);
        expect(translated, isNot(key), reason: '$lang: "$key"');
        expect(
          cyrillic.hasMatch(translated),
          isFalse,
          reason: '$lang: "$key" -> "$translated"',
        );
      }
    }
  });

  test('локализация SFTP: динамические шаблоны и подписи ошибок', () {
    expect(
      translateRu('Укажите приватный ключ SSH', languageCode: 'en'),
      'Enter SSH private key',
    );
    expect(
      translateRu(
        'Укажите парольную фразу приватного ключа',
        languageCode: 'en',
      ),
      'Enter private key passphrase',
    );
    expect(
      translateRu('Укажите пароль', languageCode: 'de'),
      'Geben Sie ein: Passwort',
    );
    expect(
      translateRu('Укажите токен доступа', languageCode: 'es'),
      'Introduzca token de acceso',
    );
    expect(
      translateRu(
        'Резервная копия lan-sync-backup-20261227-090000.lsyncbackup не найдена на SFTP-сервере',
        languageCode: 'en',
      ),
      'Backup lan-sync-backup-20261227-090000.lsyncbackup not found on the SFTP server',
    );
    expect(
      translateRu(
        'Путь «backups» на SFTP-сервере занят файлом, а не папкой',
        languageCode: 'en',
      ),
      'Path "backups" on the SFTP server is occupied by a file, not a folder',
    );
    expect(
      translateRu(
        'Превышено время ожидания ответа SFTP-сервера при операции «скачивание резервной копии»',
        languageCode: 'en',
      ),
      'SFTP server response timed out during operation "backup download"',
    );
    expect(
      translateRu(
        'SFTP-сервер не поддерживает операцию «удаление резервной копии»',
        languageCode: 'de',
      ),
      contains('SFTP-Server unterstützt den Vorgang'),
    );
    expect(
      translateRu(
        'Не удалось выполнить операцию SFTP «загрузка резервной копии»',
        languageCode: 'es',
      ),
      contains('No se pudo realizar la operación SFTP'),
    );
  });
}
