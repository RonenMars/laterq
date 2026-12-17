import { useQuery } from '@tanstack/react-query';
import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';

import { httpApi, jobKeys, type Job } from '@modules/core/api';
import { PILES, jobsInPile, shortName, when } from '@modules/core/format/job';

import { useJobs } from './useJobs';

const OPEN_KEY = 'laterq-open-jobs';

function loadOpen(): Set<string> {
	try {
		const raw = sessionStorage.getItem(OPEN_KEY);
		return new Set(raw ? (JSON.parse(raw) as string[]) : []);
	} catch {
		return new Set();
	}
}

function JobLog({ name, open }: { name: string; open: boolean }) {
	const q = useQuery({
		queryKey: jobKeys.log(name),
		queryFn: () => httpApi.getLog(name),
		enabled: open,
		refetchInterval: () => (open && document.visibilityState !== 'hidden' ? 10_000 : false),
		retry: false,
	});
	useEffect(() => {
		if (!open) return;
		const el = document.querySelector<HTMLElement>(`[data-log="${CSS.escape(name)}"]`);
		if (el) el.scrollTop = el.scrollHeight;
	}, [name, open, q.data]);
	if (!open) return null;
	const text = q.isError
		? q.error.message === 'no log'
			? 'No log: the job has not run.'
			: q.error.message
		: (q.data ?? '…');
	return (
		<pre
			data-log={name}
			className="mx-3 mb-3 max-h-80 overflow-auto whitespace-pre-wrap rounded-sm border border-rule bg-night p-2 font-mono text-xs"
		>
			{text}
		</pre>
	);
}

function Card({ job, open, onToggle }: { job: Job; open: boolean; onToggle: () => void }) {
	const wait = job.waiting_on_cancelled
		? 'waiting on a cancelled job'
		: job.waiting_on_dependency
			? `waiting on ${shortName(job.depends_on ?? '')}`
			: '';
	return (
		<article
			className={`mb-2 rounded-md bg-card ${job.pile === 'running' ? 'ring-1 ring-lime' : ''} ${job.pile === 'failed' ? 'ring-1 ring-bad' : ''}`}
		>
			<button
				type="button"
				aria-expanded={open}
				onClick={onToggle}
				className="flex w-full flex-col items-start gap-0.5 px-3 py-2 text-left"
			>
				<span className="flex w-full items-center gap-2">
					{job.pile === 'running' && (
						<span className="running-dot inline-block size-2 shrink-0 rounded-full bg-lime" aria-hidden="true" />
					)}
					<span className="font-semibold">{shortName(job.name)}</span>
					<span className="ml-auto font-mono text-mute text-xs">{when(job.due)}</span>
				</span>
				<span className="font-mono text-mute text-xs">
					{job.kind}
					{job.repo ? ` · ${job.repo}` : ''}
				</span>
				{wait && <span className={`text-xs ${job.waiting_on_cancelled ? 'text-bad' : 'text-lime'}`}>{wait}</span>}
			</button>
			{open && (
				<>
					<dl className="grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-0.5 px-3 pb-2 font-mono text-xs">
						<dt className="text-mute">name</dt>
						<dd className="m-0 wrap-anywhere">{job.name}</dd>
						<dt className="text-mute">pile</dt>
						<dd className="m-0">{job.pile}</dd>
						{job.from && (
							<>
								<dt className="text-mute">from</dt>
								<dd className="m-0">{job.from}</dd>
							</>
						)}
						{job.cwd && (
							<>
								<dt className="text-mute">cwd</dt>
								<dd className="m-0 wrap-anywhere">{job.cwd}</dd>
							</>
						)}
					</dl>
					<JobLog name={job.name} open={open} />
					<p className="px-3 pb-3">
						<Link to={`/jobs/${encodeURIComponent(job.name)}`} className="text-magenta text-sm">
							Open job
						</Link>
					</p>
				</>
			)}
		</article>
	);
}

export function Board() {
	const { data, error, isFetching, refetch } = useJobs();
	const [open, setOpen] = useState(loadOpen);
	const jobs = data?.jobs ?? [];
	const toggle = (name: string) => {
		setOpen((prev) => {
			const next = new Set(prev);
			if (next.has(name)) next.delete(name);
			else next.add(name);
			sessionStorage.setItem(OPEN_KEY, JSON.stringify([...next]));
			return next;
		});
	};
	return (
		<>
			<header className="mb-4 flex flex-wrap items-end justify-between gap-3">
				<div>
					<h1 className="m-0 font-semibold text-3xl tracking-tight">Later queue</h1>
					<p className="mt-1 mb-0 text-mute text-sm">{data ? `as of ${data.generated_at}` : 'Loading…'}</p>
				</div>
				<button
					type="button"
					onClick={() => void refetch()}
					className="min-h-11 rounded-md bg-magenta px-4 font-semibold text-night"
				>
					{isFetching ? 'Refreshing…' : 'Refresh'}
				</button>
			</header>
			{error && <output className="mb-4 block border-bad border-l-4 bg-card px-4 py-3">{error.message}</output>}
			<div className="grid gap-4 md:grid-cols-2 xl:grid-cols-5">
				{PILES.map((p) => {
					const list = jobsInPile(jobs, p.id);
					return (
						<section key={p.id}>
							<h2
								className={`m-0 mb-2 border-b-2 pb-1 font-semibold text-sm ${p.tone === 'hot' ? 'border-lime text-lime' : p.tone === 'bad' ? 'border-bad text-bad' : 'border-ink'}`}
							>
								{p.label} <span className="font-mono font-normal text-mute">{list.length}</span>
							</h2>
							{list.length === 0 ? (
								<p className="text-mute text-sm">None.</p>
							) : (
								list.map((j) => <Card key={j.name} job={j} open={open.has(j.name)} onToggle={() => toggle(j.name)} />)
							)}
						</section>
					);
				})}
			</div>
		</>
	);
}
