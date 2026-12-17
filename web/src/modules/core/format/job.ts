import type { Job, Pile } from '@modules/core/api';

export const PILES: { id: Pile; label: string; tone: 'plain' | 'hot' | 'bad' }[] = [
	{ id: 'inbox', label: 'Inbox', tone: 'plain' },
	{ id: 'pending', label: 'Pending', tone: 'plain' },
	{ id: 'running', label: 'Running', tone: 'hot' },
	{ id: 'done', label: 'Done (last day)', tone: 'plain' },
	{ id: 'failed', label: 'Failed (last day)', tone: 'bad' },
];

const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

export const shortName = (n: string) => n.replace(/^\d{4}-\d\d-\d\dT\d\d-\d\d_/, '').replace(/\.job$/, '');

export const when = (s: string) => {
	const m = String(s || '').match(/^(\d{4})-(\d\d)-(\d\d)T(\d\d)[-:](\d\d)/);
	return m ? `${MON[+m[2] - 1]} ${+m[3]}, ${m[4]}:${m[5]}` : String(s || '');
};

/** Dependents follow the job they wait on, so a chain reads top to bottom. */
export const orderPending = (jobs: Job[]): Job[] => {
	const pending = jobs.filter((j) => j.pile === 'pending');
	const byName = new Map(pending.map((j) => [j.name, j]));
	const seen = new Set<string>();
	const out: Job[] = [];
	const walk = (j: Job) => {
		if (seen.has(j.name)) return;
		seen.add(j.name);
		const dep = j.depends_on ? byName.get(j.depends_on) : undefined;
		if (dep) walk(dep);
		out.push(j);
	};
	pending.forEach(walk);
	return out;
};

export const jobsInPile = (jobs: Job[], pile: Pile): Job[] =>
	pile === 'pending' ? orderPending(jobs) : jobs.filter((j) => j.pile === pile);

/** Jobs linked by depends_on, in any pile, root first; a job with no listed link in or out is left out. */
export const chains = (jobs: Job[]): Job[][] => {
	const names = new Set(jobs.map((j) => j.name));
	const next = new Map<string, Job[]>();
	for (const j of jobs)
		if (j.depends_on && names.has(j.depends_on)) next.set(j.depends_on, [...(next.get(j.depends_on) ?? []), j]);
	const walk = (j: Job): Job[] => [j, ...(next.get(j.name) ?? []).flatMap(walk)];
	return jobs
		.filter((j) => !(j.depends_on && names.has(j.depends_on)) && next.has(j.name))
		.sort((a, b) => a.name.localeCompare(b.name))
		.map(walk);
};

/** Where a chain stopped: its first failed job, or the first that waits on a cancelled one. */
export const stoppedAt = (chain: Job[]): string | undefined =>
	chain.find((j) => j.pile === 'failed' || j.waiting_on_cancelled)?.name;
