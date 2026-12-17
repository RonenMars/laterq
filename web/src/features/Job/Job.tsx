import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';

import { activityKeys, httpApi, jobKeys } from '@modules/core/api';
import { shortName, when } from '@modules/core/format/job';

import { useJobs } from '@features/Board';

export function Job() {
	const { name: raw } = useParams();
	const name = raw ? decodeURIComponent(raw) : '';
	const nav = useNavigate();
	const qc = useQueryClient();
	const { data } = useJobs();
	const job = data?.jobs.find((j) => j.name === name);
	const activity = useQuery({ queryKey: activityKeys.all, queryFn: () => httpApi.listActivity(500) });
	const events = (activity.data?.events ?? []).filter((e) => e.job === name);
	const log = useQuery({
		queryKey: jobKeys.log(name),
		queryFn: () => httpApi.getLog(name),
		enabled: Boolean(name),
		refetchInterval: () => (document.visibilityState === 'hidden' ? false : 10_000),
		retry: false,
	});
	const [at, setAt] = useState('');
	const [chain, setChain] = useState(false);
	const [msg, setMsg] = useState('');
	const move = useMutation({
		mutationFn: () => httpApi.moveJob(name, at),
		onSuccess: () => {
			setMsg(`Moved to ${at}`);
			void qc.invalidateQueries({ queryKey: jobKeys.all });
		},
		onError: (e: Error) => setMsg(e.message),
	});
	const cancel = useMutation({
		mutationFn: () => httpApi.cancelJob(name, chain),
		onSuccess: (r) => {
			void qc.invalidateQueries({ queryKey: jobKeys.all });
			nav('/');
			setMsg(`Cancelled ${r.job}`);
		},
		onError: (e: Error) => setMsg(e.message),
	});
	if (!name) return <p>Missing job name.</p>;
	const logText = log.isError
		? log.error.message === 'no log'
			? 'No log: the job has not run.'
			: log.error.message
		: (log.data ?? '…');
	return (
		<>
			<p className="mt-0 mb-4">
				<Link to="/" className="text-magenta">
					← Board
				</Link>
			</p>
			<h1 className="mt-0 font-semibold text-3xl">{job ? shortName(job.name) : name}</h1>
			{job ? (
				<p className="font-mono text-mute text-sm">
					{job.pile} · {job.kind} · {when(job.due)}
					{job.repo ? ` · ${job.repo}` : ''}
				</p>
			) : (
				<p className="text-mute">Not in the last-day list. The log still loads if it exists.</p>
			)}
			{msg && <output className="block border-magenta border-l-4 bg-card px-4 py-3">{msg}</output>}
			<pre className="max-h-[50vh] overflow-auto whitespace-pre-wrap rounded-md border border-rule bg-card p-3 font-mono text-xs">
				{logText}
			</pre>
			{events.length > 0 && (
				<>
					<h2 className="mt-6 mb-2 font-semibold text-lg">Events</h2>
					<ol className="m-0 list-none p-0 text-sm">
						{events.map((e) => (
							<li key={`${e.ts}-${e.event}`} className="border-rule border-b py-1">
								<time className="mr-3 font-mono text-mute">{when(e.ts)}</time>
								<span className="font-semibold text-lime">{e.event}</span>
								{e.pr && <span className="ml-2 font-mono">#{e.pr}</span>}
								{e.detail && <span className="ml-2">{e.detail}</span>}
							</li>
						))}
					</ol>
				</>
			)}
			{(job?.pile === 'pending' || job?.pile === 'inbox') && (
				<div className="mt-6 flex flex-col gap-4 sm:flex-row">
					<form
						className="flex flex-wrap items-end gap-2"
						onSubmit={(e) => {
							e.preventDefault();
							move.mutate();
						}}
					>
						<label className="flex flex-col gap-1 text-sm">
							Move to
							<input
								value={at}
								onChange={(e) => setAt(e.target.value)}
								placeholder="21:15 or 2026-12-16T21-15"
								required
								className="min-h-11 min-w-56 rounded-md border border-rule bg-night px-3"
							/>
						</label>
						<button
							type="submit"
							className="min-h-11 rounded-md bg-magenta px-4 font-semibold text-night"
							disabled={move.isPending}
						>
							Move
						</button>
					</form>
					<form
						className="flex flex-wrap items-center gap-3"
						onSubmit={(e) => {
							e.preventDefault();
							if (window.confirm(`Cancel ${shortName(name)}?`)) cancel.mutate();
						}}
					>
						<label className="flex items-center gap-2 text-sm">
							<input type="checkbox" checked={chain} onChange={(e) => setChain(e.target.checked)} />
							Cancel the chain
						</label>
						<button
							type="submit"
							className="min-h-11 rounded-md border border-bad px-4 text-bad"
							disabled={cancel.isPending}
						>
							Cancel
						</button>
					</form>
				</div>
			)}
		</>
	);
}
