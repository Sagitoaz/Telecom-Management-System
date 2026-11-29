// Giữ một MySQL session độc lập (docker exec -i ... mysql) để mô phỏng giao dịch/khoá giữ lâu.
// Dùng C# để đọc stdout bất đồng bộ an toàn (PowerShell script block không chạy được trên thread nền).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;

public class SqlSession
{
    private readonly Process _p;
    private readonly List<string> _lines = new List<string>();
    private readonly object _lk = new object();
    private int _marker = 0;
    public string Name { get; private set; }
    public bool Closed { get; private set; }

    public SqlSession(string name, string dockerExe, string container, string user, string password, string db)
    {
        Name = name;
        var psi = new ProcessStartInfo(dockerExe)
        {
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };
        psi.Environment["MYSQL_PWD"] = password;
        psi.ArgumentList.Add("exec");
        psi.ArgumentList.Add("-i");
        psi.ArgumentList.Add("-e");
        psi.ArgumentList.Add("MYSQL_PWD");
        psi.ArgumentList.Add(container);
        psi.ArgumentList.Add("sh");
        psi.ArgumentList.Add("-c");
        psi.ArgumentList.Add("mysql -u" + user + " -N -B --force --unbuffered --default-character-set=utf8mb4 " + db + " 2>&1");
        _p = new Process { StartInfo = psi };
        _p.OutputDataReceived += (s, e) => { if (e.Data != null) lock (_lk) { _lines.Add(e.Data); } };
        _p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (_lk) { _lines.Add("[stderr] " + e.Data); } };
        _p.Start();
        _p.BeginOutputReadLine();
        _p.BeginErrorReadLine();
    }

    // Gửi SQL, không chờ kết quả (dùng cho câu lệnh có thể bị chặn).
    public void Send(string sql)
    {
        _p.StandardInput.WriteLine(sql);
        _p.StandardInput.Flush();
    }

    // Gửi SQL rồi chờ marker; trả về các dòng output sinh ra trong khoảng đó. Hết hạn => ném lỗi.
    public string[] Run(string sql, int timeoutMs)
    {
        int start; string mark;
        lock (_lk) { start = _lines.Count; mark = "MARK_" + (++_marker) + "_" + Name; }
        Send(sql);
        Send("SELECT '" + mark + "';");
        if (!WaitFor(mark, timeoutMs, start)) throw new TimeoutException("SqlSession[" + Name + "] quá thời gian chờ marker sau: " + sql);
        lock (_lk)
        {
            var res = new List<string>();
            for (int i = start; i < _lines.Count; i++) if (_lines[i] != mark) res.Add(_lines[i]);
            return res.ToArray();
        }
    }

    public bool WaitFor(string text, int timeoutMs, int fromIndex)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            lock (_lk) { for (int i = fromIndex; i < _lines.Count; i++) if (_lines[i].Contains(text)) return true; }
            Thread.Sleep(20);
        }
        return false;
    }

    public int LineCount { get { lock (_lk) { return _lines.Count; } } }

    public string[] Snapshot()
    {
        lock (_lk) { return _lines.ToArray(); }
    }

    // Luôn ROLLBACK/UNLOCK trước khi thoát để không để lại lock.
    public void Close()
    {
        if (Closed) return;
        Closed = true;
        try { Send("ROLLBACK;"); Send("UNLOCK TABLES;"); Send("exit"); } catch { }
        try { if (!_p.WaitForExit(4000)) _p.Kill(true); } catch { }
    }
}
