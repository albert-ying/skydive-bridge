// The demo replays one recorded run of `skydive ask --wait`. Every string on screen comes from
// run.json: the run's command, the lines it printed and Skydive's Result section, with the home
// folder written as ~. Only the timing is compressed; the clock counts up to the recorded time.
import { loadFont as loadInter } from "@remotion/google-fonts/Inter";
import { loadFont as loadMono } from "@remotion/google-fonts/JetBrainsMono";
import React from "react";
import { AbsoluteFill, Easing, interpolate, spring, useCurrentFrame, useVideoConfig } from "remotion";
import run from "./run.json";

const { fontFamily: sans } = loadInter("normal", { weights: ["400", "500", "600"] });
const { fontFamily: mono } = loadMono("normal", { weights: ["400", "500"] });

export const FPS = 30;
export const WIDTH = 1600;
export const HEIGHT = 600;

const INK = "#1d1d1f";
const SOFT = "#6e6e73";
const LINE = "#e3e3e6";
const PANEL = "#f7f7f8";
const SKY = "#0a7cff";
const DONE = "#1f9d55";

// Timeline, in frames.
const typeStart = 18;
const typeRate = 1.7; // characters per frame
const cmdEnd = typeStart + Math.ceil(run.command.length / typeRate);
const queuedAt = cmdEnd + 12;
const launcherAt = queuedAt + 22;
const words = run.instruction.split(" ");
const handStart = launcherAt + 16;
const handRate = run.how === "typed" ? 2.4 : 0.36; // characters per frame when typed, words per frame when said
const handEnd = handStart + Math.ceil(run.how === "typed" ? run.instruction.length / handRate : words.length / handRate);
const returnAt = handEnd + 10;
const kickedAt = returnAt + 12;
const runningAt = kickedAt + 20;
const doneAt = runningAt + 150;
const resultAt = doneAt + 16;
const resultRate = 3.2;
const resultText = run.result.join("\n");
const resultEnd = resultAt + Math.ceil(resultText.length / resultRate);
export const DURATION = resultEnd + 100;

const clamp = { extrapolateLeft: "clamp", extrapolateRight: "clamp" } as const;

const typed = (text: string, frame: number, start: number, rate: number) =>
  text.slice(0, Math.max(0, Math.floor((frame - start) * rate)));

const fade = (frame: number, at: number, len = 10) =>
  interpolate(frame, [at, at + len], [0, 1], { ...clamp, easing: Easing.out(Easing.cubic) });

const Cursor: React.FC<{ frame: number; color?: string }> = ({ frame, color = INK }) => (
  <span style={{ opacity: Math.floor(frame / 15) % 2 === 0 ? 1 : 0, color }}>▍</span>
);

const Terminal: React.FC<{ frame: number }> = ({ frame }) => {
  const line = (at: number, text: string, color = INK, weight = 400, key?: string) =>
    frame >= at ? (
      <div key={key} style={{ opacity: fade(frame, at, 6), color, fontWeight: weight }}>
        {text}
      </div>
    ) : null;
  const result = typed(resultText, frame, resultAt, resultRate);
  const waiting = frame >= kickedAt + 10 && frame < doneAt;
  return (
    <div
      style={{
        position: "absolute",
        left: 48,
        top: 48,
        width: 920,
        height: HEIGHT - 96,
        background: PANEL,
        border: `1px solid ${LINE}`,
        borderRadius: 16,
        overflow: "hidden",
      }}
    >
      <div style={{ height: 42, borderBottom: `1px solid ${LINE}`, display: "flex", alignItems: "center", paddingLeft: 18, gap: 8 }}>
        {["#ff5f57", "#febc2e", "#28c840"].map((c) => (
          <div key={c} style={{ width: 12, height: 12, borderRadius: 6, background: c }} />
        ))}
        <div style={{ flex: 1, textAlign: "center", marginRight: 70, fontFamily: sans, fontSize: 15, color: SOFT }}>
          {run.agent}
        </div>
      </div>
      <div
        style={{
          padding: "20px 26px",
          fontFamily: mono,
          fontSize: 18,
          lineHeight: 1.6,
          whiteSpace: "pre-wrap",
          wordBreak: "break-word",
          color: INK,
        }}
      >
        <div>
          <span style={{ color: SOFT }}>$ </span>
          {typed(run.command, frame, typeStart, typeRate)}
          {frame < cmdEnd + 8 ? <Cursor frame={frame} /> : null}
        </div>
        {line(queuedAt, run.queued, SOFT)}
        {run.kicked.map((text, i) => line(kickedAt + i * 4, text, SOFT, 400, `k${i}`))}
        {line(kickedAt + run.kicked.length * 4 + 2, run.started)}
        {waiting ? (
          <div>
            <Cursor frame={frame} color={SOFT} />
          </div>
        ) : null}
        {line(doneAt + 4, run.done, DONE, 500)}
        {result ? <div>{result}</div> : null}
      </div>
    </div>
  );
};

const COL = 1008;
const COLW = 544;

const Label: React.FC<{ children: React.ReactNode; color?: string }> = ({ children, color = SOFT }) => (
  <div style={{ fontFamily: sans, fontSize: 15, color, marginBottom: 10, fontWeight: 500 }}>{children}</div>
);

const card: React.CSSProperties = {
  background: "white",
  border: `1.5px solid ${LINE}`,
  borderRadius: 18,
  boxShadow: "0 10px 30px rgba(0,0,0,0.06)",
  padding: "18px 20px",
};

// The top of the right column follows the instruction: the launcher, then Skydive at work, then
// the file the task asked for.
const Stage: React.FC<{ frame: number }> = ({ frame }) => {
  const { fps } = useVideoConfig();
  const pop = spring({ frame: frame - launcherAt, fps, config: { damping: 18, stiffness: 160 } });
  const launcherOut = interpolate(frame, [returnAt + 4, returnAt + 14], [1, 0], clamp);
  const workIn = fade(frame, returnAt + 14, 10);
  const workOut = interpolate(frame, [doneAt, doneAt + 8], [1, 0], clamp);
  const fileIn = fade(frame, doneAt + 8, 12);
  const said = run.how === "said";
  const pressed = !said && frame >= returnAt && frame < returnAt + 8;
  const handed = said
    ? words.slice(0, Math.max(0, Math.floor((frame - handStart) * handRate))).join(" ")
    : typed(run.instruction, frame, handStart, handRate);
  const speaking = said && frame >= handStart && frame < handEnd;
  const bars = [0, 1, 2, 3, 4].map((i) => (speaking ? 5 + 13 * Math.abs(Math.sin((frame + i * 7) / 3.2)) : 4));
  const elapsed = Math.round(
    interpolate(frame, [runningAt, doneAt], [0, run.seconds], { ...clamp, easing: Easing.inOut(Easing.quad) }),
  );
  const clock = `${Math.floor(elapsed / 60)}:${String(elapsed % 60).padStart(2, "0")}`;
  const sweep = ((frame - runningAt) % 45) / 45;
  return (
    <>
      {frame >= launcherAt && launcherOut > 0 ? (
        <div
          style={{
            position: "absolute",
            left: COL,
            top: 48,
            width: COLW,
            opacity: Math.min(pop, launcherOut),
            transform: `translateY(${(1 - pop) * -14}px)`,
          }}
        >
          <Label>Skydive launcher</Label>
          <div style={{ ...card, borderColor: pressed ? SKY : LINE, minHeight: 160, fontFamily: sans, fontSize: 20, lineHeight: 1.45, color: INK }}>
            {said ? (handed ? `“${handed}${handed.length === run.instruction.length ? "”" : ""}` : "") : handed}
            {!said && frame < returnAt ? <Cursor frame={frame} color={SKY} /> : null}
            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 14, color: pressed || said ? SKY : SOFT, marginTop: 10 }}>
              <div style={{ display: "flex", alignItems: "center", gap: 3, height: 20 }}>
                {said ? bars.map((h, i) => <div key={i} style={{ width: 3, height: h, borderRadius: 2, background: SKY }} />) : null}
              </div>
              <div>{said ? "spoken with say" : "Return"}</div>
            </div>
          </div>
        </div>
      ) : null}
      {frame >= returnAt + 14 && workOut > 0 ? (
        <div style={{ position: "absolute", left: COL, top: 48, width: COLW, opacity: Math.min(workIn, workOut) }}>
          <Label color={SKY}>Skydive is working</Label>
          <div style={{ ...card, minHeight: 160 }}>
            <div style={{ display: "flex", justifyContent: "space-between", fontFamily: mono, fontSize: 17, color: INK }}>
              <span>{run.taskShort}</span>
              <span style={{ color: SKY }}>{clock}</span>
            </div>
            <div style={{ position: "relative", height: 4, borderRadius: 2, background: "#eef4ff", marginTop: 64, overflow: "hidden" }}>
              <div style={{ position: "absolute", left: `${sweep * 130 - 30}%`, width: "30%", height: 4, borderRadius: 2, background: SKY }} />
            </div>
          </div>
        </div>
      ) : null}
      {frame >= doneAt + 8 ? (
        <div style={{ position: "absolute", left: COL, top: 48, width: COLW, opacity: fileIn }}>
          <Label color={DONE}>Skydive finished in {run.secondsLabel}</Label>
          <div style={{ ...card, minHeight: 160, fontFamily: mono, fontSize: 17, lineHeight: 1.6 }}>
            <div style={{ color: SOFT, fontSize: 13 }}>{run.file.path}</div>
            <div style={{ color: INK, marginTop: 10, fontSize: 20 }}>{run.file.text}</div>
          </div>
        </div>
      ) : null}
    </>
  );
};

const LANES = ["inbox", "running", "done"] as const;
const LANEW = 172;
const GAP = (COLW - 3 * LANEW) / 2;
const laneX = (i: number) => COL + i * (LANEW + GAP);
const LANETOP = 330;
const LANEH = HEIGHT - 48 - LANETOP;

const Queue: React.FC<{ frame: number }> = ({ frame }) => {
  const { fps } = useVideoConfig();
  const toRunning = spring({ frame: frame - runningAt, fps, config: { damping: 20, stiffness: 90 } });
  const toDone = spring({ frame: frame - doneAt, fps, config: { damping: 20, stiffness: 90 } });
  const pos = frame < doneAt ? toRunning : 1 + toDone;
  const chipX = interpolate(pos, [0, 1, 2], [laneX(0), laneX(1), laneX(2)]);
  const lane = pos < 0.5 ? 0 : pos < 1.5 ? 1 : 2;
  const chipColor = [INK, SKY, DONE][lane];
  return (
    <>
      <div style={{ position: "absolute", left: COL, top: LANETOP - 30 }}>
        <Label>~/Skydive</Label>
      </div>
      {LANES.map((name, i) => (
        <div
          key={name}
          style={{
            position: "absolute",
            left: laneX(i),
            top: LANETOP,
            width: LANEW,
            height: LANEH,
            border: `1px solid ${LINE}`,
            borderRadius: 14,
            background: lane === i && frame >= queuedAt ? PANEL : "white",
          }}
        >
          <div style={{ fontFamily: mono, fontSize: 16, color: SOFT, padding: "12px 14px" }}>{name}/</div>
        </div>
      ))}
      <div
        style={{
          position: "absolute",
          left: chipX + 10,
          top: LANETOP + 52,
          width: LANEW - 20,
          opacity: fade(frame, queuedAt, 8),
          background: "white",
          border: `1.5px solid ${chipColor}`,
          borderRadius: 10,
          padding: "10px 6px",
          fontFamily: mono,
          fontSize: 11,
          whiteSpace: "nowrap",
          lineHeight: 1.4,
          color: chipColor,
          textAlign: "center",
        }}
      >
        {run.taskShort}
      </div>
    </>
  );
};

export const Demo: React.FC = () => {
  const frame = useCurrentFrame();
  return (
    <AbsoluteFill style={{ background: "white" }}>
      <Terminal frame={frame} />
      <Stage frame={frame} />
      <Queue frame={frame} />
    </AbsoluteFill>
  );
};
