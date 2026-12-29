"use client";

import { useState } from "react";
import "../../../styles/screens/pages.css";
import "../../../styles/screens/games.css";
import type { Game } from "@/bridge/types";
import { useGames } from "@/lib/nova/useGames";
import { linkNeedsSetup, useLinkStatus } from "@/lib/nova/useLinkStatus";
import { usePlatform } from "@/lib/nova/platform";
import { GameSettingsDialog } from "../GameSettingsDialog";
import { GameTile } from "../GameTile";
import { GamesSetupNote, HELPER_OLD, NO_GAMES_YET, useGamesLocked, usePlay } from "../GameShelf";
import { ScreenShell, Toggle } from "../ui";

/** Everything found on the cloud PC, and which of it shows on Home. */
export function GamesScreen() {
  const mac = usePlatform();
  const link = useLinkStatus(mac);
  const { status, play, show, setSettings } = useGames();
  const start = usePlay(play);
  const locked = useGamesLocked();
  const [settingsFor, setSettingsFor] = useState<Game | null>(null);
  const games = status?.games ?? [];
  const setup = mac && games.length === 0 ? linkNeedsSetup(link) : false;

  const group = (title: string, note: string, list: Game[]) =>
    list.length > 0 && (
      <section className="games-group" aria-label={title}>
        <h2 className="games-group-title">{title}</h2>
        <p className="games-group-note">{note}</p>
        <ul className="games-grid">
          {list.map((game) => (
            <li key={game.id} className="games-item">
              <GameTile
                game={game}
                locked={locked}
                pending={status?.pending?.id === game.id}
                onPlay={(g) => void start(g)}
              />
              <span className="games-name">{game.name}</span>
              <span className="games-home">
                <Toggle
                  checked={game.shown}
                  onChange={(on) => void show(game, on)}
                  label={`Show ${game.name} on Home`}
                />
                On Home
              </span>
              <button
                type="button"
                className="game-setup"
                data-game-id={game.id}
                aria-label={`Set up ${game.name}`}
                onClick={() => setSettingsFor(game)}
              >
                Set up
              </button>
            </li>
          ))}
        </ul>
      </section>
    );

  return (
    <ScreenShell>
      <div className="page-body nova-scroll">
        <div className="games-head nova-rise">
          <h1 className="page-title">Games</h1>
          <p>One click starts your PC and opens the game. Home shows the six you played last.</p>
        </div>
        <div className="nova-rise-late">
          {games.length === 0 &&
            (setup === null ? null : setup ? (
              <GamesSetupNote />
            ) : (
              <p className="games-empty">{status?.helper === "old" ? HELPER_OLD : NO_GAMES_YET}</p>
            ))}
          {group("Installed games", "From Steam and Epic on your cloud PC.", games.filter((g) => g.source !== "shortcut"))}
          {group(
            "Desktop shortcuts",
            "Everything else on your cloud PC's desktop, for games from other launchers.",
            games.filter((g) => g.source === "shortcut"),
          )}
        </div>
      </div>
      {settingsFor && (
        <GameSettingsDialog
          game={settingsFor}
          active={status?.active?.id === settingsFor.id}
          onClose={() => setSettingsFor(null)}
          onSave={setSettings}
        />
      )}
    </ScreenShell>
  );
}
