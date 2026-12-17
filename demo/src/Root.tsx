import { Composition } from "remotion";
import { Demo, DURATION, FPS, HEIGHT, WIDTH } from "./Demo";

export const Root = () => (
  <Composition id="Demo" component={Demo} durationInFrames={DURATION} fps={FPS} width={WIDTH} height={HEIGHT} />
);
