export type Pile = 'inbox' | 'pending' | 'running' | 'done' | 'failed';

export type Job = {
	name: string;
	pile: Pile;
	due: string;
	kind: string;
	waiting_on_cancelled: boolean;
	waiting_on_dependency: boolean;
	repo?: string;
	depends_on?: string;
	from?: string;
	budget_usd?: number | string;
	cwd?: string;
	finished?: string;
	token?: string;
};

export type JobsResponse = { generated_at: string; jobs: Job[] };

export type ActivityEvent = {
	ts: string;
	event: string;
	job?: string;
	repo?: string;
	from?: string;
	detail?: string;
	pr?: string;
	sha?: string;
};

export type ReportInfo = { name: string; size: number; modified: string };

export type QueueBody = {
	prompt?: string;
	review?: boolean;
	at?: string;
	cwd?: string;
	kind?: string;
	run?: string;
	only?: string;
	repo?: string;
	pr?: string;
	branch?: string;
	commit?: string;
	tag?: string;
	message?: string;
	depends_on?: string;
	budget?: string;
	from?: string;
};

export type LaterOk = { ok: true; job: string; pile: string };
export type LaterErr = { ok: false; error: string };
