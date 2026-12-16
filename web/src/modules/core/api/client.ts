import type { ActivityEvent, Job, JobsResponse, LaterErr, LaterOk, QueueBody, ReportInfo } from './types';

async function getJson<T>(path: string): Promise<T> {
	const res = await fetch(path);
	const body: unknown = await res.json().catch(() => ({}));
	if (!res.ok) {
		const err =
			body && typeof body === 'object' && 'error' in body ? String((body as { error: unknown }).error) : res.statusText;
		throw new Error(err);
	}
	return body as T;
}

async function getText(path: string): Promise<string> {
	const res = await fetch(path);
	const text = await res.text();
	if (res.status === 404) throw new Error('no log');
	if (!res.ok) throw new Error(text.trim() || res.statusText);
	return text;
}

async function postJson<T>(path: string, body: object): Promise<T> {
	const res = await fetch(path, {
		method: 'POST',
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify(body),
	});
	const reply: unknown = await res.json().catch(() => ({}));
	if (!res.ok) {
		const err = reply && typeof reply === 'object' && 'error' in reply ? String((reply as LaterErr).error) : res.statusText;
		throw new Error(err);
	}
	return reply as T;
}

export const httpApi = {
	listJobs: () => getJson<JobsResponse>('/api/jobs'),
	getLog: (job: string) => getText(`/api/log?job=${encodeURIComponent(job)}`),
	listActivity: (limit = 500) => getJson<{ events: ActivityEvent[] }>(`/api/activity?limit=${limit}`),
	listReports: () => getJson<{ reports: ReportInfo[] }>('/api/reports'),
	getReport: (name: string) => getText(`/api/reports/${encodeURIComponent(name)}`),
	listWorktrees: () => getJson<{ root: string; worktrees: string[] }>('/api/worktrees'),
	queueJob: (body: QueueBody) => postJson<LaterOk>('/api/jobs', body),
	moveJob: (name: string, at: string) => postJson<LaterOk>(`/api/jobs/${encodeURIComponent(name)}/move`, { at }),
	cancelJob: (name: string, chain = false) => postJson<LaterOk>(`/api/jobs/${encodeURIComponent(name)}/cancel`, { chain }),
};

export type Api = typeof httpApi;
export type { Job };
