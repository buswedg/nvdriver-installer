using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Media;
using NVDriverInstaller.Services;

namespace NVDriverInstaller;

public static class Program
{
    [DllImport("kernel32.dll")]
    private static extern bool AttachConsole(int dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AllocConsole();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FreeConsole();

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    private const int ATTACH_PARENT_PROCESS = -1;
    private const int SW_SHOWNORMAL = 1;

    [STAThread]
    public static void Main(string[] args)
    {
        // Handle CLI verbs or --resume headlessly without booting WPF window
        if (args.Length > 0 && !args[0].StartsWith("/"))
        {
            var isResume = args.Any(a => a.Equals("--resume", StringComparison.OrdinalIgnoreCase));

            if (!Console.IsOutputRedirected)
            {
                if (isResume)
                {
                    // Always allocate a dedicated visible console when --resume is run directly
                    // (never attach to a hidden RunOnce parent console).
                    FreeConsole();
                    AllocConsole();
                    var hwnd = GetConsoleWindow();
                    if (hwnd != IntPtr.Zero)
                    {
                        ShowWindow(hwnd, SW_SHOWNORMAL);
                        SetForegroundWindow(hwnd);
                    }
                }
                else if (!AttachConsole(ATTACH_PARENT_PROCESS))
                {
                    AllocConsole();
                }

                try
                {
                    var stdOut = new StreamWriter(Console.OpenStandardOutput()) { AutoFlush = true };
                    Console.SetOut(stdOut);
                    var stdErr = new StreamWriter(Console.OpenStandardError()) { AutoFlush = true };
                    Console.SetError(stdErr);
                }
                catch
                {
                    // Ignore stream setup failures
                }
            }

            if (isResume)
            {
                if (!SystemInspector.IsElevated())
                {
                    var exePath = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "NVDriverInstaller.exe");
                    try
                    {
                        Console.WriteLine("[*] Requesting Administrator privileges to resume workflow...");
                        var psi = new ProcessStartInfo(exePath, "--resume")
                        {
                            UseShellExecute = true,
                            Verb = "runas",
                            WorkingDirectory = AppContext.BaseDirectory
                        };
                        using var elevated = Process.Start(psi);
                        elevated?.WaitForExit();
                        Environment.ExitCode = elevated?.ExitCode ?? 1;
                        return;
                    }
                    catch (Exception ex)
                    {
                        AppLogger.LogInstallError("Program.--resume elevation", ex);
                        Console.ForegroundColor = ConsoleColor.Red;
                        Console.WriteLine($"[!] Administrator elevation failed or was cancelled: {ex.Message}");
                        Console.ResetColor();
                        Console.WriteLine("\nPress Enter to close this window...");
                        try { Console.ReadLine(); } catch { }
                        Environment.ExitCode = 1;
                        return;
                    }
                }

                var isSafeMode = SystemInspector.IsSafeMode();
                try
                {
                    Console.Title = isSafeMode
                        ? "NVDriver Installer - Safe Mode DDU Cleanup"
                        : "NVDriver Installer - Driver Installation Phase";
                }
                catch { }

                Console.ForegroundColor = ConsoleColor.Cyan;
                Console.WriteLine("================================================================");
                if (isSafeMode)
                {
                    Console.WriteLine("         NVDriver Installer - Safe Mode DDU Cleanup             ");
                }
                else
                {
                    Console.WriteLine("         NVDriver Installer - Driver Installation Phase         ");
                }
                Console.WriteLine("================================================================\n");
                Console.ResetColor();

                Console.ForegroundColor = ConsoleColor.Yellow;
                Console.WriteLine($"  Operating Mode:  {(isSafeMode ? "Windows Safe Mode" : "Normal Windows Session")}");
                Console.WriteLine($"  Phase:           {(isSafeMode ? "Display Driver Uninstaller (DDU) Purge" : "Driver Package Setup & System Finalization")}");
                Console.WriteLine($"  Application:     {AppContext.BaseDirectory}\n");
                Console.ResetColor();

                Console.ForegroundColor = ConsoleColor.DarkGray;
                Console.WriteLine("----------------------------------------------------------------");
                if (isSafeMode)
                {
                    Console.WriteLine("  The driver cleanup process is running. Please do not close    ");
                    Console.WriteLine("  this window. Display may flicker during cleanup.              ");
                }
                else
                {
                    Console.WriteLine("  Installing clean NVIDIA drivers. If interactive setup wizard   ");
                    Console.WriteLine("  opens, proceed through the standard NVIDIA setup prompts.     ");
                }
                Console.WriteLine("----------------------------------------------------------------\n");
                Console.ResetColor();

                var progress = new SyncProgress<string>(msg =>
                {
                    if (msg.StartsWith("[ERROR]", StringComparison.OrdinalIgnoreCase))
                    {
                        Console.ForegroundColor = ConsoleColor.Red;
                        Console.WriteLine($"[-] {msg}");
                        Console.ResetColor();
                    }
                    else if (msg.Contains("success", StringComparison.OrdinalIgnoreCase) || msg.Contains("finished", StringComparison.OrdinalIgnoreCase))
                    {
                        Console.ForegroundColor = ConsoleColor.Green;
                        Console.WriteLine($"[+] {msg}");
                        Console.ResetColor();
                    }
                    else
                    {
                        Console.WriteLine($"[*] {msg}");
                    }
                });

                var (ok, msg) = WorkflowCoordinator.ResumeWorkflowAsync(progress).GetAwaiter().GetResult();

                Console.WriteLine();
                if (!ok)
                {
                    Console.ForegroundColor = ConsoleColor.Red;
                    Console.WriteLine("================================================================");
                    Console.WriteLine($" [!] Operation failed: {msg}");
                    Console.WriteLine("================================================================");
                    Console.ResetColor();
                    if (!Console.IsOutputRedirected)
                    {
                        Console.WriteLine("\nPress Enter to close this window...");
                        try { Console.ReadLine(); } catch { }
                    }
                    Environment.ExitCode = 1;
                    return;
                }
                else
                {
                    Console.ForegroundColor = ConsoleColor.Green;
                    Console.WriteLine("================================================================");
                    Console.WriteLine(" [+] Phase completed successfully!");
                    Console.WriteLine("================================================================");
                    Console.ResetColor();
                    if (isSafeMode)
                    {
                        Console.ForegroundColor = ConsoleColor.Yellow;
                        Console.WriteLine("\nSystem returning to Normal Mode shortly...");
                        Console.ResetColor();
                        Thread.Sleep(5000);
                    }
                    else
                    {
                        Thread.Sleep(2000);
                    }
                    Environment.ExitCode = 0;
                    return;
                }
            }

            CliDispatcher.RunAsync(args).GetAwaiter().GetResult();
            return;
        }

        // GUI execution: Force SoftwareOnly rendering for Safe Mode & display teardown resilience
        RenderOptions.ProcessRenderMode = RenderMode.SoftwareOnly;

        AppDomain.CurrentDomain.UnhandledException += (s, e) =>
        {
            if (e.ExceptionObject is Exception ex)
            {
                AppLogger.LogError("AppDomain UnhandledException", ex);
            }
        };

        AppLogger.Log($"NVDriver Installer starting (PID {Environment.ProcessId}, OS: {Environment.OSVersion})");

        var app = new App();
        app.DispatcherUnhandledException += (s, e) =>
        {
            AppLogger.LogError("DispatcherUnhandledException", e.Exception);
        };

        app.InitializeComponent();

        var mainWindow = new MainWindow();
        app.Run(mainWindow);
        AppLogger.Log("NVDriver Installer shut down cleanly.");
    }
}
