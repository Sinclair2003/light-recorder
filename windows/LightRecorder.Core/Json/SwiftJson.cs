using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace LightRecorder.Core.Json;

/// Swift Codable 与 C# 的 JSON 兼容层：
/// - review.json 用 Apple 参考日期（2001-01-01 UTC 起的秒数，Double）；
/// - session.json / Settings.json 用 ISO8601（无分数秒）；
/// - Swift 默认省略值为 null 的可选属性（JsonIgnoreCondition.WhenWritingNull）。
public static class SwiftJson
{
    /// 2001-01-01T00:00:00Z 与 1970-01-01T00:00:00Z 相差的秒数。
    public const long AppleReferenceEpochOffset = 978307200;

    public static DateTime FromAppleReference(double seconds) =>
        DateTimeOffset.FromUnixTimeSeconds((long)(seconds + AppleReferenceEpochOffset)).UtcDateTime;

    public static double ToAppleReference(DateTime utc) =>
        new DateTimeOffset(utc.ToUniversalTime()).ToUnixTimeSeconds() - AppleReferenceEpochOffset;

    /// Swift JSONEncoder 默认日期策略（deferredToDate）：Apple 参考秒数。
    public sealed class AppleDateConverter : JsonConverter<DateTime>
    {
        public override DateTime Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            if (reader.TokenType == JsonTokenType.Number) return FromAppleReference(reader.GetDouble());
            if (reader.TokenType == JsonTokenType.String)
            {
                if (reader.TryGetDateTime(out var dt)) return dt;
                return DateTime.Parse(reader.GetString()!, CultureInfo.InvariantCulture).ToUniversalTime();
            }
            throw new JsonException("期望日期为数值或字符串");
        }

        public override void Write(Utf8JsonWriter writer, DateTime value, JsonSerializerOptions options)
        {
            writer.WriteNumberValue(ToAppleReference(value));
        }
    }

    public sealed class AppleNullableDateConverter : JsonConverter<DateTime?>
    {
        public override DateTime? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            if (reader.TokenType == JsonTokenType.Null) return null;
            if (reader.TokenType == JsonTokenType.Number) return FromAppleReference(reader.GetDouble());
            if (reader.TokenType == JsonTokenType.String)
                return DateTime.Parse(reader.GetString()!, CultureInfo.InvariantCulture).ToUniversalTime();
            throw new JsonException("期望日期为数值或字符串");
        }

        public override void Write(Utf8JsonWriter writer, DateTime? value, JsonSerializerOptions options)
        {
            if (value.HasValue) writer.WriteNumberValue(ToAppleReference(value.Value));
            else writer.WriteNullValue();
        }
    }

    /// ISO8601 无分数秒，形如 2026-12-21T07:14:29Z（与 Swift .iso8601 一致）。
    public sealed class IsoDateConverter : JsonConverter<DateTime>
    {
        private const string Format = "yyyy-MM-dd'T'HH:mm:ss'Z'";

        public override DateTime Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            var text = reader.GetString() ?? throw new JsonException("期望日期字符串");
            if (DateTime.TryParseExact(text, Format, CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var exact))
                return exact;
            return DateTime.Parse(text, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal);
        }

        public override void Write(Utf8JsonWriter writer, DateTime value, JsonSerializerOptions options)
        {
            var utc = value.ToUniversalTime();
            if (utc.Kind == DateTimeKind.Unspecified) utc = DateTime.SpecifyKind(utc, DateTimeKind.Utc);
            writer.WriteStringValue(utc.ToString(Format, CultureInfo.InvariantCulture));
        }
    }

    public sealed class IsoNullableDateConverter : JsonConverter<DateTime?>
    {
        private static readonly IsoDateConverter Single = new();

        public override DateTime? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            if (reader.TokenType == JsonTokenType.Null) return null;
            return Single.Read(ref reader, typeToConvert, options);
        }

        public override void Write(Utf8JsonWriter writer, DateTime? value, JsonSerializerOptions options)
        {
            if (value.HasValue) Single.Write(writer, value.Value, options);
            else writer.WriteNullValue();
        }
    }

    /// Swift Codable 输出 camelCase 键（createdAt、schemaVersion…），null 属性省略。
    public static JsonSerializerOptions AppleDates(bool pretty = false, bool writeIndented = false) => new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        WriteIndented = pretty || writeIndented,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    public static JsonSerializerOptions AppleDatesIndented { get; } = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        WriteIndented = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };
}
