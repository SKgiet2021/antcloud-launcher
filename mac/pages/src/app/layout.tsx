import type { Metadata } from "next";
import "./fonts.css";
import "./globals.css";
import "@/styles/tokens.css";
import "@/styles/nova-kit.css";
import "@zakisheriff/liquid-glass/styles.css";
import "@/styles/glass.css";
import "@/styles/motion.css";

export const metadata: Metadata = {
  title: "Antcloud — personal cloud PC",
  description:
    "Antcloud personal cloud machine. Plan minutes as a fuel gauge, a physical start switch, a pilot light for keep-alive.",
  icons: { icon: "/favicon.ico" },
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" data-theme="dark" suppressHydrationWarning>
      <body className="antialiased" spellCheck={false}>
        {children}
      </body>
    </html>
  );
}
