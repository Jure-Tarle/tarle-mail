"use client";

import { useEffect, useRef } from "react";

const BAR_COUNT = 32;

/**
 * Live level bars for the microphone while dictating, newest level on the right.
 * Bars are updated straight in the DOM each frame, so React does not re-render 60 times a second.
 */
export function DictationWaveform({ stream, className = "" }: { stream: MediaStream; className?: string }) {
	const barsRef = useRef<HTMLDivElement | null>(null);

	useEffect(() => {
		const AudioContextClass = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
		if (!AudioContextClass) return;
		const context = new AudioContextClass();
		const analyser = context.createAnalyser();
		analyser.fftSize = 512;
		const source = context.createMediaStreamSource(stream);
		source.connect(analyser);
		const samples = new Uint8Array(analyser.fftSize);
		const levels = new Array<number>(BAR_COUNT).fill(0);
		let frame = 0;
		let last = 0;
		const draw = (time: number) => {
			frame = requestAnimationFrame(draw);
			if (time - last < 60) return;
			last = time;
			analyser.getByteTimeDomainData(samples);
			let sum = 0;
			for (const sample of samples) sum += ((sample - 128) / 128) ** 2;
			// Speech sits around 0.02–0.2 RMS; the square root lifts quiet speech into view.
			const level = Math.min(1, Math.sqrt(Math.sqrt(sum / samples.length)) * 1.6);
			levels.shift();
			levels.push(level);
			const bars = barsRef.current?.children;
			if (!bars) return;
			for (let index = 0; index < bars.length; index += 1) (bars[index] as HTMLElement).style.transform = `scaleY(${Math.max(0.12, levels[index])})`;
		};
		frame = requestAnimationFrame(draw);
		return () => {
			cancelAnimationFrame(frame);
			source.disconnect();
			void context.close();
		};
	}, [stream]);

	return (
		<div ref={barsRef} aria-hidden="true" className={`flex h-5 items-center justify-end gap-[3px] ${className}`}>
			{Array.from({ length: BAR_COUNT }, (_, index) => <span key={index} className="h-full w-[3px] shrink-0 origin-center rounded-full bg-red-500 transition-transform duration-75" style={{ transform: "scaleY(0.12)" }} />)}
		</div>
	);
}
