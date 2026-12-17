import { useQuery } from '@tanstack/react-query';
import { useState } from 'react';
import { Link } from 'react-router-dom';

import { activityKeys, httpApi } from '@modules/core/api';
import { shortName, when } from '@modules/core/format/job';

export function Activity() {
	const { data, error } = useQuery({
		queryKey: activityKeys.all,
		queryFn: () => httpApi.listActivity(500),
		refetchInterval: () => (document.visibilityState === 'hidden' ? false : 10_000),
	});
	const all = data?.events ?? [];
	const [repo, setRepo] = useState('');
	const [from, setFrom] = useState('');
	const options = (key: 'repo' | 'from') => [...new Set(all.map((e) => e[key]).filter(Boolean) as string[])].sort();
	const events = all.filter((e) => (!repo || e.repo === repo) && (!from || e.from === from));
	return (
		<>
			<h1 className="mt-0 font-semibold text-3xl">Activity</h1>
			<p className="text-mute text-sm">Newest first. What the queue wrote to activity.jsonl; no prompt text.</p>
			<div className="mb-4 flex flex-wrap gap-4 text-sm">
				{(
					[
						['Repo', 'repo', repo, setRepo],
						['Caller', 'from', from, setFrom],
					] as const
				).map(([label, key, value, set]) => (
					<label key={key} className="flex items-center gap-2">
						{label}
						<select
							value={value}
							onChange={(e) => set(e.target.value)}
							className="rounded-sm border border-rule bg-card px-2 py-1"
						>
							<option value="">All</option>
							{options(key).map((o) => (
								<option key={o}>{o}</option>
							))}
						</select>
					</label>
				))}
			</div>
			{error && <output className="block border-bad border-l-4 bg-card px-4 py-3">{error.message}</output>}
			{events.length === 0 && !error ? (
				<p className="text-mute">No events yet.</p>
			) : (
				<ol className="m-0 list-none p-0">
					{[...events].reverse().map((e, i) => (
						<li key={`${e.ts}-${e.event}-${e.job ?? i}`} className="border-rule border-b py-3">
							<div className="flex flex-wrap gap-x-3 gap-y-1">
								<time className="font-mono text-mute text-sm">{when(e.ts)}</time>
								<span className="font-semibold text-lime">{e.event}</span>
								{e.job?.endsWith('.job') ? (
									<Link to={`/jobs/${encodeURIComponent(e.job)}`} className="font-mono text-magenta text-sm">
										{shortName(e.job)}
									</Link>
								) : (
									e.job && <span className="font-mono text-sm">{e.job}</span>
								)}
								{e.repo && <span className="font-mono text-sm">{e.repo}</span>}
								{e.pr && <span className="font-mono text-sm">#{e.pr}</span>}
							</div>
							{(e.detail || e.from) && (
								<p className="mt-1 mb-0 text-sm">
									{e.from ? `${e.from}: ` : ''}
									{e.detail}
								</p>
							)}
						</li>
					))}
				</ol>
			)}
		</>
	);
}
