import { describe, expect, it } from 'vitest';

import type { Job } from '@modules/core/api';
import { orderPending, shortName, when } from './job';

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
