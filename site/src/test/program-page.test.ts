import { describe, expect, it } from "vitest";

import { getContent, locales } from "@/data/i18n";
import type { Block, Locale } from "@/data/types";
import { pathForLocale } from "@/lib/locale";

function columns(locale: Locale) {
  const section = getContent(locale).pages.program.sections.find((s) => s.kind === "columns");
  if (section?.kind !== "columns") throw new Error("no columns section");
  return section;
}

describe("Program page", () => {
  it.each(locales)("links every table of contents entry to a heading (%s)", (locale) => {
    const { toc, blocks } = columns(locale);
    const ids = blocks.flatMap((b) => (b.type === "h2" ? [`#${b.id}`] : []));

    expect(toc.map((t) => t.href)).toEqual(ids);
  });

  it.each(locales)("shows a profile that is valid JSON (%s)", (locale) => {
    const profile = columns(locale).blocks.find(
      (b): b is Extract<Block, { type: "code" }> => b.type === "code" && b.code.startsWith('{\n  "version"'),
    );

    expect(JSON.parse(profile?.code ?? "").modes).toHaveLength(2);
  });

  it("has the same blocks in both languages", () => {
    const [fr, en] = locales.map((l) => columns(l).blocks.map((b) => b.type));

    expect(fr).toEqual(en);
  });

  it("switches language on the same page", () => {
    expect(pathForLocale("/programmer", "en")).toBe("/en/program");
    expect(pathForLocale("/en/program", "fr")).toBe("/programmer");
    expect(pathForLocale("/en/", "fr")).toBe("/");
  });
});
