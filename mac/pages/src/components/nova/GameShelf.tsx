"use client";

import { useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import "../../styles/screens/games.css";
import type { Game } from "@/bridge/types";
import { useGames } from "@/lib/nova/useGames";
import { linkNeedsSetup, useLinkStatus } from "@/lib/nova/useLinkStatus";
import { usePlatform } from "@/lib/nova/platform";
import { useNova } from "@/lib/nova/useNova";
import { dismissErrorToIdle, goStart } from "@/lib/nova/sessionActions";
import { NIGHT_WINDOW, type SessionState } from "@/lib/nova/types";
import { GameTile } from "./GameTile";
import { GameSettingsDialog } from "./GameSettingsDialog";
import { Btn } from "./ui";

const ON_HOME = 6;

export const HELPER_OLD = "The helper on your cloud PC needs an update before it can list your games.";
export const NO_GAMES_YET = "Your games show up here about half a minute into your next stream.";

/** Mac, no games, link not set up: where to find the one-time setup. */
export function GamesSetupNote() {
  return (
    <p className="games-empty">
      Your games can show up here. This needs a one-time setup in Settings, under{" "}
      <Link to="/settings" state={{ section: "helper" }}>
        PC helper
      </Link>
      .
    </p>
  );
}

/** Starting is impossible while the PC shuts down, and outside a night plan's hours. */
export function useGamesLocked(): boolean {
  const n = useNova();
  const state = n.snapshot.state;
  return (
    state === "Cooldown" ||
    state === "LoggedOut" ||
    (state === "Idle" && n.flags.nightPlan && !n.night.isOpen)
  );
}

/** Asks the app to open a game, then follows it to the page that shows the progress. */
export function usePlay(play: (game: Game) => Promise<boolean>) {
  const nav = useNavigate();
  const state: SessionState = useNova().snapshot.state;
  return async (game: Game) => {
    // In a running stream the app brings the stream itself to the front.
    if (!(await play(game)) || state === "Streaming") return;
    if (state === "Error") await dismissErrorToIdle();
    goStart(nav);
  };
}

/** Home: the last played games, one click away. */
export function GameShelf({ className }: { className?: string }) {
  const n = useNova();
  const mac = usePlatform();
  const link = useLinkStatus(mac);
  const { status, play, setSettings } = useGames();
  const start = usePlay(play);
  const locked = useGamesLocked();
  const [pointed, setPointed] = useState<Game | null>(null);
  const [settingsFor, setSettingsFor] = useState<Game | null>(null);
  if (!status) return null;

  // On a Mac without games there is nothing to show until the link is set up.
  if (mac && status.games.length === 0) {
    const setup = linkNeedsSetup(link);
    if (setup === null || setup) return null;
  }

  const shown = status.games.filter((game) => game.shown).slice(0, ON_HOME);
  const running = n.snapshot.state === "Streaming";
  const nightClosed = n.snapshot.state === "Idle" && n.flags.nightPlan && !n.night.isOpen;
  const hint = status.pending
    ? `${status.pending.name} opens by itself.`
    : locked
      ? nightClosed
        ? `Night plans can start a game from ${NIGHT_WINDOW.open}.`
        : "You can start a game once your PC is off."
      : n.remaining <= 0
        ? "No plan time left"
        : pointed
          ? `Play ${pointed.name}`
          : running
            ? "One click opens it in your stream."
            : "One click starts your PC and opens the game.";

  return (
    <section className={`shelf ${className ?? ""}`} aria-label="Your games">
      <div className="shelf-head">
        <h2 className="shelf-title">Your games</h2>
        {status.games.length > 0 && <Link to="/games">All games</Link>}
      </div>
      {shown.length > 0 ? (
        <>
          <div className="shelf-grid">
            {shown.map((game) => (
              <div className="shelf-item" key={game.id}>
                <GameTile
                  game={game}
                  locked={locked}
                  pending={status.pending?.id === game.id}
                  onPlay={(g) => void start(g)}
                  onPoint={setPointed}
                />
                <button
                  type="button"
                  className="game-setup"
                  data-game-id={game.id}
                  aria-label={`Set up ${game.name}`}
                  onClick={() => setSettingsFor(game)}
                >
                  Set up
                </button>
              </div>
            ))}
          </div>
          <p className="shelf-hint" aria-live="polite">
            {hint}
          </p>
        </>
      ) : (
        <p className="shelf-empty">
          {status.helper === "old" ? HELPER_OLD : status.games.length > 0 ? (
            <>
              No Steam or Epic games were found. <Link to="/games">Choose what to show here</Link>
            </>
          ) : (
            NO_GAMES_YET
          )}
        </p>
      )}
      {settingsFor && (
        <GameSettingsDialog
          game={settingsFor}
          active={status.active?.id === settingsFor.id}
          onClose={() => setSettingsFor(null)}
          onSave={setSettings}
        />
      )}
    </section>
  );
}

/** While the PC starts: which game comes up by itself, and a way out. */
export function PendingGame() {
  const { status, cancel } = useGames();
  if (!status?.pending) return null;
  return (
    <div className="pending-game" role="status">
      <span>
        <b>{status.pending.name}</b> opens by itself once the stream is running.
      </span>
      <Btn variant="ghost" className="btn-sm" onClick={() => void cancel()}>
        Don&apos;t open it
      </Btn>
    </div>
  );
}
