"use client";

import type { Game } from "@/bridge/types";
import { useGamePicture } from "@/lib/nova/useGames";

/** One game. A cover already carries the title, so the name is only written on tiles without one. */
export function GameTile({
  game,
  pending = false,
  locked = false,
  onPlay,
  onPoint,
}: {
  game: Game;
  pending?: boolean;
  locked?: boolean;
  onPlay: (game: Game) => void;
  onPoint?: (game: Game | null) => void;
}) {
  const picture = useGamePicture(game);
  const cover = picture != null && game.shape === "tall";
  return (
    <button
      type="button"
      className="game-tile"
      aria-label={`Play ${game.name}`}
      aria-disabled={locked || undefined}
      data-pending={pending || undefined}
      data-shape={picture ? (game.shape ?? "icon") : undefined}
      onClick={() => {
        if (!locked) onPlay(game);
      }}
      onPointerEnter={() => onPoint?.(game)}
      onPointerLeave={() => onPoint?.(null)}
      onFocus={() => onPoint?.(game)}
      onBlur={() => onPoint?.(null)}
    >
      {picture && <img src={picture} alt="" draggable={false} />}
      {!cover && <span className="game-tile-name">{game.name}</span>}
    </button>
  );
}
