using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class VmauthResponseParserTests
{
    [Theory]
    [InlineData("true", true)]
    [InlineData("false", false)]
    [InlineData("{\"data\":{\"status\":true}}", true)]
    [InlineData("{\"message\":\"success\",\"data\":{\"status\":false}}", false)]
    [InlineData("{\"success\":true}", true)]
    [InlineData("{\"accepted\":true}", true)]
    [InlineData("{\"result\":true}", true)]
    [InlineData("{\"ok\":true}", true)]
    [InlineData("{\"data\":{\"status\":\"true\"}}", false)]
    [InlineData("", false)]
    [InlineData("not json", false)]
    public void Parses_known_shapes(string json, bool expected)
    {
        Assert.Equal(expected, VmauthResponseParser.Parse(json));
    }
}
