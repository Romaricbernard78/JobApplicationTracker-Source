Set-StrictMode -Version Latest

function Initialize-JatChromePipeTransport {
    if ('JatChromePipeTransport' -as [type]) {
        return
    }

    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;

public static class JatChromePipeTransport
{
    private static readonly ConcurrentQueue<string> Messages = new ConcurrentQueue<string>();
    private static readonly object Sync = new object();
    private static Thread Worker;
    private static volatile bool Running;
    private static volatile bool Accepting = true;
    private static NamedPipeServerStream CurrentPipe;
    private static string ActivePipeName;

    public static void Start(string pipeName)
    {
        if (String.IsNullOrWhiteSpace(pipeName))
            throw new ArgumentException("Pipe name is required.", "pipeName");

        lock (Sync)
        {
            if (Running)
            {
                if (!String.Equals(ActivePipeName, pipeName, StringComparison.Ordinal))
                    throw new InvalidOperationException("Chrome communication is already running on another pipe.");
                return;
            }

            ActivePipeName = pipeName;
            Accepting = true;
            Running = true;
            Worker = new Thread(() => Listen(pipeName));
            Worker.IsBackground = true;
            Worker.Name = "JobApplicationTracker Chrome communication";
            Worker.Start();
        }
    }

    private static void Listen(string pipeName)
    {
        while (Running)
        {
            NamedPipeServerStream pipe = null;
            try
            {
                pipe = new NamedPipeServerStream(
                    pipeName,
                    PipeDirection.InOut,
                    1,
                    PipeTransmissionMode.Byte,
                    PipeOptions.CurrentUserOnly);

                lock (Sync) CurrentPipe = pipe;
                pipe.WaitForConnection();

                using (pipe)
                using (var reader = new StreamReader(pipe, new UTF8Encoding(false), false, 4096, true))
                using (var writer = new StreamWriter(pipe, new UTF8Encoding(false), 4096, true) { AutoFlush = true })
                {
                    string message = reader.ReadLine();
                    if (String.IsNullOrWhiteSpace(message))
                    {
                        writer.WriteLine("{\"status\":\"error\",\"message\":\"empty request\"}");
                    }
                    else if (message.Length > 1048576)
                    {
                        writer.WriteLine("{\"status\":\"error\",\"message\":\"request too large\"}");
                    }
                    else
                    {
                        lock (Sync)
                        {
                            if (!Accepting)
                            {
                                writer.WriteLine("{\"status\":\"shutting_down\"}");
                            }
                            else if (Messages.Count >= 100)
                            {
                                writer.WriteLine("{\"status\":\"error\",\"message\":\"request queue full\"}");
                            }
                            else
                            {
                                Messages.Enqueue(message);
                                writer.WriteLine("{\"status\":\"queued\"}");
                            }
                        }
                    }
                }
            }
            catch (ObjectDisposedException) { }
            catch (IOException) { }
            catch (Exception) { }
            finally
            {
                lock (Sync)
                {
                    if (Object.ReferenceEquals(CurrentPipe, pipe))
                        CurrentPipe = null;
                }
                if (pipe != null)
                    pipe.Dispose();
            }
        }
    }

    public static string Dequeue()
    {
        string message;
        return Messages.TryDequeue(out message) ? message : null;
    }

    public static string[] Snapshot()
    {
        lock (Sync)
        {
            return Messages.ToArray();
        }
    }

    public static void BeginShutdown()
    {
        lock (Sync)
        {
            Accepting = false;
        }
    }

    public static string Send(string pipeName, string message, int timeoutMilliseconds)
    {
        using (var client = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.None))
        {
            client.Connect(timeoutMilliseconds);
            using (var writer = new StreamWriter(client, new UTF8Encoding(false), 4096, true) { AutoFlush = true })
            using (var reader = new StreamReader(client, new UTF8Encoding(false), false, 4096, true))
            {
                writer.WriteLine(message);
                return reader.ReadLine();
            }
        }
    }

    public static bool IsRunning
    {
        get { return Running; }
    }

    public static void Stop()
    {
        Thread worker;
        lock (Sync)
        {
            Running = false;
            Accepting = false;
            if (CurrentPipe != null)
                CurrentPipe.Dispose();
            worker = Worker;
            Worker = null;
            ActivePipeName = null;
        }

        if (worker != null && worker.IsAlive)
            worker.Join(1500);

        string ignored;
        while (Messages.TryDequeue(out ignored)) { }
    }
}
'@ -ErrorAction Stop
}

function Get-JatChromePipeName {
    [CmdletBinding()]
    param()

    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    return 'JobApplicationTracker_' + ($sid -replace '[^A-Za-z0-9]', '_')
}

function Start-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    Initialize-JatChromePipeTransport
    $pipeName = [string]$Context['PipeName']
    if ([string]::IsNullOrWhiteSpace($pipeName)) {
        $pipeName = Get-JatChromePipeName
    }

    [JatChromePipeTransport]::Start($pipeName)
    $script:JatChromePipeName = $pipeName

    return [PSCustomObject]@{
        ServiceId = 'Communication.Chrome'
        Status = 'Started'
        PipeName = $pipeName
    }
}

function Receive-JatChromeRequest {
    [CmdletBinding()]
    param()

    if (-not ('JatChromePipeTransport' -as [type])) {
        return $null
    }

    $message = [JatChromePipeTransport]::Dequeue()
    if ([string]::IsNullOrWhiteSpace($message)) {
        return $null
    }
    if ($message.Length -gt 1048576) {
        throw 'Chrome request exceeds the 1 MB message limit.'
    }

    $request = ConvertFrom-Json -InputObject $message -AsHashtable -ErrorAction Stop
    if ($request -isnot [System.Collections.IDictionary]) {
        throw 'Chrome request must be a JSON object.'
    }
    if ([string]::IsNullOrWhiteSpace([string]$request['action'])) {
        throw 'Chrome request does not declare an action.'
    }

    return $request
}

function Stop-JatChromeReception {
    [CmdletBinding()]
    param()

    if ('JatChromePipeTransport' -as [type]) {
        [JatChromePipeTransport]::BeginShutdown()
    }
}

function Get-JatChromePendingCapturePaths {
    [CmdletBinding()]
    param()

    if (-not ('JatChromePipeTransport' -as [type])) {
        return @()
    }

    $paths = [System.Collections.Generic.List[string]]::new()
    foreach ($rawMessage in [JatChromePipeTransport]::Snapshot()) {
        if ([string]::IsNullOrWhiteSpace($rawMessage)) { continue }

        $request = ConvertFrom-Json -InputObject $rawMessage -AsHashtable -ErrorAction Stop
        if ($request -isnot [System.Collections.IDictionary]) {
            throw 'A queued Chrome message is not a JSON object; pending captures cannot be safely identified.'
        }

        if ([string]$request['action'] -ne 'capture') { continue }
        $capturePath = [string]$request['path']
        if ([string]::IsNullOrWhiteSpace($capturePath)) {
            throw 'A queued Chrome capture has no file path; temporary-file cleanup was cancelled for safety.'
        }

        $paths.Add([System.IO.Path]::GetFullPath($capturePath))
    }

    return @($paths.ToArray())
}

function Send-JatChromeRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [Parameter(Mandatory)][object]$Message,
        [Parameter()][ValidateRange(100, 30000)][int]$TimeoutMilliseconds = 2000
    )

    Initialize-JatChromePipeTransport
    if ($Message -is [string]) {
        $payload = $Message
    }
    else {
        $payload = ConvertTo-Json -InputObject $Message -Depth 32 -Compress -ErrorAction Stop
    }

    if ($payload.Length -gt 1048576) {
        throw 'Chrome request exceeds the 1 MB message limit.'
    }

    return [JatChromePipeTransport]::Send($PipeName, $payload, $TimeoutMilliseconds)
}

function Stop-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    if ('JatChromePipeTransport' -as [type]) {
        [JatChromePipeTransport]::Stop()
    }
    $script:JatChromePipeName = $null
}

Export-ModuleMember -Function @(
    'Start-JatService',
    'Stop-JatService',
    'Get-JatChromePipeName',
    'Receive-JatChromeRequest',
    'Get-JatChromePendingCapturePaths',
    'Stop-JatChromeReception',
    'Send-JatChromeRequest'
)
