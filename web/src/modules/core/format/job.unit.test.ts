import { describe, expect, it } from 'vitest';

import type { Job } from '@modules/core/api';
import { chains, orderPending, shortName, stoppedAt, when } from './job';

const job = (name: string, depends_on?: string): Job => ({
	name,
	pile: 'pending',
	due: name.slice(0, 16),
	kind: 'merge-pr',
	waiting_on_cancelled: false,
	waiting_on_dependency: Boolean(depends_on),
	depends_on,
});

describe('shortName', () => {
	it('drops the stamp prefix and .job', () => {
		expect(shortName('2026-12-15T21-49_first.job')).toBe('first');
	});
});

describe('when', () => {
	it('formats a stamp with a hyphen in the time', () => {
		expect(when('2026-12-15T21-49')).toBe('Dec 15, 21:49');
	});
	it('formats an ISO-ish stamp with a colon in the time', () => {
		expect(when('2026-12-15T21:49:00')).toBe('Dec 15, 21:49');
	});
});

describe('orderPending', () => {
	it('puts a dependency before the job that waits on it', () => {
		const a = job('2026-12-15T21-49_first.job');
		const b = job('2026-12-15T21-50_second.job', a.name);
		expect(orderPending([b, a]).map((j) => j.name)).toEqual([a.name, b.name]);
	});
});

describe('chains', () => {
	it('groups linked jobs root first, across piles, and drops lone jobs', () => {
		const a = { ...job('2026-12-15T21-49_a.job'), pile: 'done' as const };
		const b = job('2026-12-15T21-50_b.job', a.name);
		const c = job('2026-12-15T21-51_c.job', b.name);
		const lone = job('2026-12-15T21-52_lone.job');
		const x = job('2026-12-14T10-00_x.job');
		const y = job('2026-12-14T10-05_y.job', x.name);
		expect(chains([c, lone, b, y, a, x]).map((ch) => ch.map((j) => shortName(j.name)))).toEqual([
			['x', 'y'],
			['a', 'b', 'c'],
		]);
	});
	it('starts a chain at the first listed job when the root fell out of the list', () => {
		const b = job('2026-12-15T21-50_b.job', '2026-12-14T00-00_gone.job');
		const c = job('2026-12-15T21-51_c.job', b.name);
		expect(chains([c, b]).map((ch) => ch.map((j) => shortName(j.name)))).toEqual([['b', 'c']]);
	});
});

describe('stoppedAt', () => {
	it('names the first failed job or the first that waits on a cancelled one', () => {
		const a = { ...job('2026-12-15T21-49_a.job'), pile: 'failed' as const };
		const b = { ...job('2026-12-15T21-50_b.job', a.name), waiting_on_cancelled: true };
		expect(stoppedAt([a, b])).toBe(a.name);
		expect(stoppedAt([job('2026-12-15T21-49_a.job'), b])).toBe(b.name);
		expect(stoppedAt([job('2026-12-15T21-49_a.job')])).toBeUndefined();
	});
});
