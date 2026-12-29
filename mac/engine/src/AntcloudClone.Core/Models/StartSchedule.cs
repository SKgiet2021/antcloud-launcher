namespace AntcloudClone.Core.Models;

/// <summary>A saved wish to have the cloud PC ready at a local time, once or on chosen weekdays.</summary>
public sealed class StartSchedule
{
    public bool Enabled { get; set; }
    /// <summary>"once" or "weekly".</summary>
    public string Mode { get; set; } = "once";
    /// <summary>Local wall-clock time of day, HH:mm.</summary>
    public string Time { get; set; } = "20:00";
    /// <summary>Local date, YYYY-MM-DD, when Mode is "once".</summary>
    public string? Date { get; set; }
    /// <summary>Days of the week, 0 = Sunday through 6 = Saturday, when Mode is "weekly".</summary>
    public List<int> Days { get; set; } = new();
    public int LeadMinutes { get; set; } = 10;
    public int UnusedMinutes { get; set; } = 20;

    public StartSchedule Clone() => new()
    {
        Enabled = Enabled,
        Mode = Mode,
        Time = Time,
        Date = Date,
        Days = new List<int>(Days),
        LeadMinutes = LeadMinutes,
        UnusedMinutes = UnusedMinutes
    };
}
