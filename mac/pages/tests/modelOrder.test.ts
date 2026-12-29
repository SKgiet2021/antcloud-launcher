import { describe, expect, it } from "vitest";
import { compareModelNames } from "@/lib/nova/vegaModel";

const newestFirst = (names: string[]) => [...names].sort(compareModelNames);

describe("model names in the picker are sorted newest version first", () => {
  it.each([
    [
      "OpenAI",
      [
        "gpt-4o",
        "gpt-4.1",
        "gpt-5",
        "gpt-6",
        "gpt-6.2",
        "gpt-6.3",
        "gpt-4o-mini",
        "gpt-4o-2024-08-06",
        "gpt-4o-2024-11-20",
        "gpt-5.2",
        "gpt-3.5-turbo",
        "o3",
        "o4-mini",
      ],
      [
        "gpt-6.3",
        "gpt-6.2",
        "gpt-6",
        "gpt-5.2",
        "gpt-5",
        "gpt-4.1",
        "gpt-4o",
        "gpt-4o-mini",
        "o4-mini",
        "gpt-4o-2024-11-20",
        "gpt-4o-2024-08-06",
        "gpt-3.5-turbo",
        "o3",
      ],
    ],
    [
      "Claude",
      [
        "claude-3-haiku",
        "claude-3-5-sonnet",
        "claude-3-5-sonnet-20240620",
        "claude-3-5-sonnet-20241022",
        "claude-sonnet-5-6",
        "claude-opus-5-6",
        "claude-haiku-5-5",
        "claude-sonnet-4",
        "claude-sonnet-4-20250514",
      ],
      [
        "claude-opus-5-6",
        "claude-sonnet-5-6",
        "claude-haiku-5-5",
        "claude-sonnet-4",
        "claude-sonnet-4-20250514",
        "claude-3-5-sonnet",
        "claude-3-5-sonnet-20241022",
        "claude-3-5-sonnet-20240620",
        "claude-3-haiku",
      ],
    ],
    [
      "Gemini",
      [
        "gemini-2.5-pro",
        "gemini-3.5-flash-lite",
        "gemini-4-live-translate",
        "gemini-3.8-flash",
        "gemini-4-live",
        "gemini-2.5-flash",
        "gemini-3.5-flash",
        "gemini-embedding-001",
      ],
      [
        "gemini-4-live",
        "gemini-4-live-translate",
        "gemini-3.8-flash",
        "gemini-3.5-flash",
        "gemini-3.5-flash-lite",
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-embedding-001",
      ],
    ],
    [
      "DeepSeek",
      [
        "deepseek-r1",
        "deepseek-v4.1-flash",
        "deepseek-v3",
        "deepseek-chat",
        "deepseek-r1-distill-qwen-32b",
        "deepseek-v3.2",
      ],
      [
        "deepseek-v4.1-flash",
        "deepseek-v3.2",
        "deepseek-v3",
        "deepseek-r1",
        "deepseek-r1-distill-qwen-32b",
        "deepseek-chat",
      ],
    ],
    [
      "Qwen",
      [
        "qwen3:8b",
        "qwen3-vl:8b",
        "qwen3-vl:32b",
        "qwen2.5:72b",
        "qwen3-max",
        "qwen3.5:max",
        "qwen2.5-72b",
      ],
      [
        "qwen3.5:max",
        "qwen3-max",
        "qwen3-vl:8b",
        "qwen3-vl:32b",
        "qwen3:8b",
        "qwen2.5-72b",
        "qwen2.5:72b",
      ],
    ],
  ])("%s", (_family, input, expected) => {
    expect(newestFirst(input as string[]) as string[]).toEqual(expected as string[]);
  });

  it("compares version numbers as numbers, not as text", () => {
    expect(newestFirst(["model-v1.2", "model-v1.10", "model-v1.9"])).toEqual([
      "model-v1.10",
      "model-v1.9",
      "model-v1.2",
    ]);
  });

  it("keeps a suggested model on top through the picker's own sort", () => {
    const pickerOrder = (names: string[], suggested: string[]) =>
      [...names]
        .map((name) => ({ name, suggested: suggested.includes(name) }))
        .sort((a, b) => {
          const top = Number(b.suggested) - Number(a.suggested);
          return top !== 0 ? top : compareModelNames(a.name, b.name);
        })
        .map((item) => item.name);
    expect(pickerOrder(["gpt-4.1", "gpt-6.2-sol", "gpt-6.3-astra", "gpt-4o", "gpt-5", "gpt-6"], ["gpt-6.2-sol"])).toEqual([
      "gpt-6.2-sol",
      "gpt-6.3-astra",
      "gpt-6",
      "gpt-5",
      "gpt-4.1",
      "gpt-4o",
    ]);
  });
});
