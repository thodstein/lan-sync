/// Интеграция с Windows: регистрация протокола `lansync://` в HKCU (работает
/// и для portable-сборки без установщика) и задачи Jump List на панели задач.
///
/// Выполняется один раз (флаг [KvKeys.windowsIntegrationConfigured]) скрытым
/// PowerShell-процессом; ошибки не влияют на запуск приложения.
library;

import 'dart:convert';
import 'dart:io';

import '../database/app_database.dart';
import 'native_bridge.dart';

class WindowsIntegration {
  WindowsIntegration._();

  /// Строит PowerShell-скрипт регистрации протокола и Jump List.
  ///
  /// [dryRun] только компилирует C#-часть и печатает статус, не изменяя
  /// реестр и не трогая Jump List (используется в тестах/диагностике).
  static String buildScript({required String exePath, bool dryRun = false}) {
    final exeB64 = base64Encode(utf8.encode(exePath));
    final script =
        r'''
$ErrorActionPreference = 'Stop'
$dryRun = __DRY_RUN__
$exePath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__EXE_B64__'))
if (-not $dryRun) {
  $protocolKey = 'HKCU:\Software\Classes\lansync'
  if (-not (Test-Path $protocolKey)) {
    New-Item -Path $protocolKey -Force | Out-Null
    Set-Item -Path $protocolKey -Value 'URL:LANSync Protocol'
    New-ItemProperty -Path $protocolKey -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
    Set-ItemProperty -Path $protocolKey -Name 'FriendlyTypeName' -Value 'LAN Sync link'
    $iconKey = $protocolKey + '\DefaultIcon'
    New-Item -Path $iconKey -Force | Out-Null
    Set-Item -Path $iconKey -Value ($exePath + ',0')
    $cmdKey = $protocolKey + '\shell\open\command'
    New-Item -Path $cmdKey -Force | Out-Null
    Set-Item -Path $cmdKey -Value ('"' + $exePath + '" "%1"')
  }
}
$code = @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace LanSync {
  [ComImport, Guid("6332debf-87b5-4670-90c0-5e57b408a49e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface ICustomDestinationList {
    void SetAppID([MarshalAs(UnmanagedType.LPWStr)] string pszAppID);
    void BeginList(out uint cMinSlots, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IObjectArray ppv);
    void AppendCategory([MarshalAs(UnmanagedType.LPWStr)] string pszCategory, [MarshalAs(UnmanagedType.Interface)] IObjectArray poa);
    void AppendKnownCategory(int category);
    void AddUserTasks([MarshalAs(UnmanagedType.Interface)] IObjectArray poa);
    void CommitList();
    void GetRemovedDestinations(ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IObjectArray ppv);
    void DeleteList([MarshalAs(UnmanagedType.LPWStr)] string pszAppID);
    void AbortList();
  }
  [ComImport, Guid("92ca9dcd-5622-4bba-a805-5e9f541bd8c9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IObjectArray {
    void GetCount(out uint pcObjects);
    void GetAt(uint uiIndex, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
  }
  [ComImport, Guid("2d3468c1-36a7-43b6-ac24-d3f02fd9607a")]
  class EnumerableObjectCollection {}
  [ComImport, Guid("5632b1a4-e38a-400a-928a-d4cd63230295"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IObjectCollection {
    void AddObject([MarshalAs(UnmanagedType.IUnknown)] object punk);
    void AddFromArray([MarshalAs(UnmanagedType.Interface)] IObjectArray poaSource);
    void RemoveObjectAt(uint uiIndex);
    void Clear();
  }
  [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IShellLinkW {
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
    void GetIDList(out IntPtr ppidl);
    void SetIDList(IntPtr pidl);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszName, int cch);
    void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszDir, int cch);
    void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszArgs, int cch);
    void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
    void GetHotkey(out short pwHotkey);
    void SetHotkey(short wHotkey);
    void GetShowCmd(out int piShowCmd);
    void SetShowCmd(int iShowCmd);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszIconPath, int cch, out int piIcon);
    void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
    void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
    void Resolve(IntPtr hwnd, uint fFlags);
    void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
  }
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
  class ShellLink {}
  [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    void GetCount(out uint cProps);
    void GetAt(uint iProp, out PROPERTYKEY pkey);
    void GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
    void SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
    void Commit();
  }
  [StructLayout(LayoutKind.Sequential)]
  struct PROPERTYKEY { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit, Size = 24)]
  struct PROPVARIANT {
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr p;
  }
  [ComImport, Guid("77f10cf0-3db5-4b06-b5ce-eab496fbf0a8")]
  class DestinationList {}

  public static class JumpList {
    static object CreateLink(string exePath, string title, string args) {
      var link = (IShellLinkW)new ShellLink();
      link.SetPath(exePath);
      link.SetArguments(args);
      link.SetWorkingDirectory(System.IO.Path.GetDirectoryName(exePath));
      link.SetIconLocation(exePath, 0);
      var store = (IPropertyStore)link;
      var key = new PROPERTYKEY { fmtid = new Guid("F29F85E0-4FF9-1068-AB91-08002B27B3D9"), pid = 2 };
      var pv = new PROPVARIANT { vt = 31, p = Marshal.StringToCoTaskMemUni(title) };
      try {
        store.SetValue(ref key, ref pv);
        store.Commit();
      } finally {
        Marshal.FreeCoTaskMem(pv.p);
      }
      return link;
    }

    public static string Apply(string exePath) {
      try {
        var list = (ICustomDestinationList)new DestinationList();
        list.SetAppID("LANSync.App");
        uint minSlots;
        var iid = new Guid("92ca9dcd-5622-4bba-a805-5e9f541bd8c9");
        IObjectArray removed;
        list.BeginList(out minSlots, ref iid, out removed);
        var col = (IObjectCollection)new EnumerableObjectCollection();
        col.AddObject(CreateLink(exePath, "Синхронизировать", "lansync://sync"));
        col.AddObject(CreateLink(exePath, "Быстрая отправка", "lansync://quick-share"));
        col.AddObject(CreateLink(exePath, "Фото-бэкап", "lansync://photo-backup"));
        col.AddObject(CreateLink(exePath, "Открыть чат", "lansync://chat"));
        list.AddUserTasks((IObjectArray)col);
        list.CommitList();
        return "ok";
      } catch (Exception ex) {
        return "error: " + ex.Message;
      }
    }
  }
}
'@
Add-Type -TypeDefinition $code -Language CSharp
if ($dryRun) {
  Write-Output ('DRYRUN ' + $exePath)
  exit 0
}
$result = [LanSync.JumpList]::Apply($exePath)
Write-Output $result
if ($result -ne 'ok') { exit 2 }
'''
            .replaceAll('__DRY_RUN__', dryRun ? r'$true' : r'$false')
            .replaceAll('__EXE_B64__', exeB64);
    return script;
  }

  /// Кодирует скрипт в base64 UTF-16LE для `powershell -EncodedCommand`.
  static String encodeCommand(String script) {
    final bytes = <int>[];
    for (final unit in script.codeUnits) {
      bytes.add(unit & 0xFF);
      bytes.add((unit >> 8) & 0xFF);
    }
    return base64Encode(bytes);
  }

  /// Однократно настраивает интеграцию Windows (протокол + Jump List).
  ///
  /// Возвращает `true`, если интеграция была выполнена или уже настроена.
  static Future<bool> ensureConfigured({required AppDatabase db}) async {
    if (!NativeBridge.isWindows) {
      return false;
    }
    try {
      final done = await db.getKv(
        KvKeys.windowsIntegrationConfigured,
        defaultValue: 'false',
      );
      if (done == 'true') {
        return true;
      }
    } catch (_) {
      // База недоступна — просто пропускаем настройку.
      return false;
    }
    final exePath = Platform.resolvedExecutable;
    if (exePath.isEmpty) {
      return false;
    }
    try {
      final script = buildScript(exePath: exePath);
      final encoded = encodeCommand(script);
      final result = await Process.run('powershell.exe', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-EncodedCommand',
        encoded,
      ]).timeout(const Duration(seconds: 25));
      if (result.exitCode == 0) {
        try {
          await db.setKv(KvKeys.windowsIntegrationConfigured, 'true');
        } catch (_) {}
        return true;
      }
    } catch (_) {
      // Интеграция не критична: приложение продолжает работать.
    }
    return false;
  }
}
