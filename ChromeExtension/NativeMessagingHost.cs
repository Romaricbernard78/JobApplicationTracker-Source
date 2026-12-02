using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

internal static class NativeMessagingHost
{
    private static JavaScriptSerializer Json = new JavaScriptSerializer();
    private static Dictionary<string, object> Config;

    private static byte[] ReadExact(Stream stream, int count)
    {
        byte[] data = new byte[count];
        int offset = 0;
        while (offset < count)
        {
            int read = stream.Read(data, offset, count - offset);
            if (read <= 0) throw new EndOfStreamException("Unexpected end of Native Messaging input.");
            offset += read;
        }
        return data;
    }

    private static void WriteMessage(Stream stream, object value)
    {
        byte[] payload = Encoding.UTF8.GetBytes(Json.Serialize(value));
        byte[] length = BitConverter.GetBytes(payload.Length);
        stream.Write(length, 0, 4);
        stream.Write(payload, 0, payload.Length);
        stream.Flush();
    }

    private static string GetString(Dictionary<string, object> value, string key)
    {
        object item;
        return value.TryGetValue(key, out item) && item != null ? Convert.ToString(item) : "";
    }

    private static string SendToApplication(string pipeName, string capturePath)
    {
        using (NamedPipeClientStream pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut))
        {
            pipe.Connect(1200);
            using (StreamWriter writer = new StreamWriter(pipe, new UTF8Encoding(false), 1024, true))
            using (StreamReader reader = new StreamReader(pipe, new UTF8Encoding(false), false, 1024, true))
            {
                Dictionary<string, object> request = new Dictionary<string, object>();
                request["action"] = "capture";
                request["path"] = capturePath;
                writer.WriteLine(Json.Serialize(request));
                writer.Flush();
                string response = reader.ReadLine();
                if (String.IsNullOrEmpty(response)) throw new IOException("The application did not acknowledge the request.");
                return response;
            }
        }
    }

    public static int Main(string[] args)
    {
        Stream input = Console.OpenStandardInput();
        Stream output = Console.OpenStandardOutput();
        try
        {
            string configPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "host-config.json");
            Config = Json.Deserialize<Dictionary<string, object>>(File.ReadAllText(configPath, Encoding.UTF8));
            byte[] lengthBytes = ReadExact(input, 4);
            int length = BitConverter.ToInt32(lengthBytes, 0);
            if (length < 1 || length > 1048576) throw new InvalidDataException("Invalid Native Messaging message length.");
            Dictionary<string, object> requestData = Json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(ReadExact(input, length)));
            if (GetString(requestData, "action") != "capture") throw new InvalidDataException("Unsupported action.");

            string capturePath = Path.GetFullPath(GetString(requestData, "path"));
            string root = Path.GetFullPath(GetString(Config, "downloadRoot")).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            if (!capturePath.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new UnauthorizedAccessException("Capture path is outside the authorized JobApplicationTracker download folder.");
            string extension = Path.GetExtension(capturePath).ToLowerInvariant();
            if (extension != ".htm" && extension != ".html") throw new InvalidDataException("Only .htm and .html files are accepted.");
            if (!File.Exists(capturePath)) throw new FileNotFoundException("Capture file does not exist.", capturePath);

            string sid = WindowsIdentity.GetCurrent().User.Value;
            string pipeName = "JobApplicationTracker_";
            foreach (char c in sid) pipeName += Char.IsLetterOrDigit(c) ? c.ToString() : "_";
            string lastError = "Named Pipe not available.";
            bool launched = false;
            for (int attempt = 0; attempt < 45; attempt++)
            {
                try
                {
                    string response = SendToApplication(pipeName, capturePath);
                    Dictionary<string, object> parsed = Json.Deserialize<Dictionary<string, object>>(response);
                    WriteMessage(output, parsed);
                    return 0;
                }
                catch (Exception ex)
                {
                    lastError = ex.Message;
                    if (!launched && attempt >= 2)
                    {
                        string appScript = GetString(Config, "applicationScript");
                        if (!File.Exists(appScript)) throw new FileNotFoundException("JobApplicationTracker PowerShell script was not found.", appScript);
                        string pwsh = GetString(Config, "pwshPath");
                        ProcessStartInfo start = new ProcessStartInfo();
                        start.FileName = pwsh;
                        start.Arguments = "-NoLogo -NoProfile -File \"" + appScript.Replace("\"", "\\\"") + "\"";
                        start.UseShellExecute = false;
                        start.CreateNoWindow = true;
                        Process.Start(start);
                        launched = true;
                    }
                    Thread.Sleep(300);
                }
            }
            throw new IOException("Could not connect to JobApplicationTracker. " + lastError);
        }
        catch (Exception ex)
        {
            try { Dictionary<string, object> error = new Dictionary<string, object>(); error["status"] = "error"; error["message"] = ex.Message; WriteMessage(output, error); } catch { }
            return 1;
        }
    }
}
