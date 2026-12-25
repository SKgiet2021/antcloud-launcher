"use client";

import { useEffect, useState } from "react";
import { useLocation } from "react-router-dom";
import { ScreenShell } from "../ui";
import "../../../styles/screens/pages.css";

const DOCS = [
  { id: "terms-and-conditions", label: "Terms" },
  { id: "privacy-policy", label: "Privacy" },
  { id: "refund-policy", label: "Refunds" },
  { id: "shipping-policy", label: "Activation" },
  { id: "disclaimer", label: "Trademarks" },
  { id: "about-this-app", label: "This app" },
  { id: "licenses", label: "Licenses" },
] as const;

type DocId = (typeof DOCS)[number]["id"];

/** Written for this app. The others are Antcloud's own words, last compared with the website on this day. */
const OURS: DocId[] = ["about-this-app", "licenses"];
const COMPARED = "24 December 2026";

const DOC_SECTIONS: Record<string, DocId> = {
  terms: "terms-and-conditions",
  "terms-and-conditions": "terms-and-conditions",
  privacy: "privacy-policy",
  "privacy-policy": "privacy-policy",
  refunds: "refund-policy",
  "refund-policy": "refund-policy",
  activation: "shipping-policy",
  "shipping-policy": "shipping-policy",
  trademarks: "disclaimer",
  disclaimer: "disclaimer",
  app: "about-this-app",
  "about-this-app": "about-this-app",
  licenses: "licenses",
};

function docFromSection(value: string | null): DocId | null {
  return value ? (DOC_SECTIONS[value.toLowerCase()] ?? null) : null;
}

/** Antcloud's published legal pages, bundled so they work offline, and two pages about this app. */
export function LegalScreen() {
  const location = useLocation();
  const initial = docFromSection(new URLSearchParams(location.search).get("section")) ?? "terms-and-conditions";
  const [doc, setDoc] = useState<DocId>(initial);
  const [result, setResult] = useState<{ doc: DocId; text: string; error: boolean }>({
    doc: initial,
    text: "",
    error: false,
  });

  useEffect(() => {
    const next = docFromSection(new URLSearchParams(location.search).get("section"));
    if (next) setDoc(next);
  }, [location.search]);
  const current = result.doc === doc ? result : { doc, text: "", error: false };

  useEffect(() => {
    let cancelled = false;
    fetch(`/legal/${doc}.md`)
      .then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        return r.text();
      })
      .then((body) => {
        if (!cancelled) setResult({ doc, text: body, error: false });
      })
      .catch(() => {
        if (!cancelled) setResult({ doc, text: "", error: true });
      });
    return () => {
      cancelled = true;
    };
  }, [doc]);

  return (
    <ScreenShell>
      <div className="legal-wrap">
        <nav className="legal-tabs" aria-label="Legal documents">
          {DOCS.map((d) => (
            <button
              key={d.id}
              type="button"
              data-on={doc === d.id || undefined}
              onClick={() => setDoc(d.id)}
            >
              {d.label}
            </button>
          ))}
        </nav>
        <article className="legal-doc nova-scroll" aria-live="polite">
          {current.error && <p>Could not load this document. Check the bundled web files.</p>}
          {!current.error && !current.text && <p>Loading…</p>}
          {current.text && !OURS.includes(doc) && (
            <p className="legal-source">
              Written by Antcloud, as published on antcloud.co on {COMPARED}. The website has the newest version.
            </p>
          )}
          {current.text
            .split(/\r?\n/)
            .map((line, i) => {
              if (!line.trim()) return null;
              if (line.startsWith("# ")) return <h1 key={i}>{line.slice(2)}</h1>;
              if (line.startsWith("## ")) return <h2 key={i}>{line.slice(3)}</h2>;
              return <p key={i}>{line}</p>;
            })}
        </article>
      </div>
    </ScreenShell>
  );
}
