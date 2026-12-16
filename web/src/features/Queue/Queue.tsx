import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useState } from 'react';
import { useNavigate } from 'react-router-dom';

import { httpApi, jobKeys, worktreeKeys, type QueueBody } from '@modules/core/api';

const empty: QueueBody = {};

export function Queue() {
	const nav = useNavigate();
	const qc = useQueryClient();
	const trees = useQuery({ queryKey: worktreeKeys.all, queryFn: httpApi.listWorktrees });
	const [body, setBody] = useState<QueueBody>(empty);
	const [prompt, setPrompt] = useState('');
	const [review, setReview] = useState(false);
	const [err, setErr] = useState('');
	const set = (k: keyof QueueBody) => (e: { target: { value: string } }) => setBody((b) => ({ ...b, [k]: e.target.value }));
	const queue = useMutation({
		mutationFn: () => {
			const payload: QueueBody = { ...body };
			for (const k of Object.keys(payload) as (keyof QueueBody)[]) {
				if (payload[k] === '') delete payload[k];
			}
			if (prompt.trim()) payload.prompt = prompt;
			if (review) payload.review = true;
			return httpApi.queueJob(payload);
		},
		onSuccess: (r) => {
			void qc.invalidateQueries({ queryKey: jobKeys.all });
			nav(`/jobs/${encodeURIComponent(r.job)}`);
		},
		onError: (e: Error) => setErr(e.message),
	});
	const field = (k: keyof QueueBody, label: string, extra?: { list?: string; placeholder?: string }) => (
		<label className="flex flex-col gap-1 text-sm">
			{label}
			<input
				value={String(body[k] ?? '')}
				onChange={set(k)}
				list={extra?.list}
				placeholder={extra?.placeholder}
				className="min-h-11 rounded-md border border-rule bg-night px-3"
			/>
		</label>
	);
	return (
		<>
			<h1 className="mt-0 font-semibold text-3xl">Queue a job</h1>
			<p className="text-mute text-sm">Same flags as `later`. No --deploy and no --token. Empty fields are omitted.</p>
			{err && <output className="block border-bad border-l-4 bg-card px-4 py-3">{err}</output>}
			<form
				className="grid max-w-xl gap-3"
				onSubmit={(e) => {
					e.preventDefault();
					setErr('');
					queue.mutate();
				}}
			>
				{field('at', 'At', { placeholder: '21:15' })}
				{field('run', 'Run', { placeholder: 'merge-pr, push-prs, fork-pr' })}
				{field('kind', 'Kind', { placeholder: 'web-test' })}
				{field('cwd', 'cwd (worktree)', { list: 'worktrees', placeholder: trees.data?.root })}
				<datalist id="worktrees">
					{(trees.data?.worktrees ?? []).map((w) => (
						<option key={w} value={`${trees.data?.root}/${w}`}>
							{w}
						</option>
					))}
				</datalist>
				{field('repo', 'Repo', { placeholder: 'owner/name' })}
				{field('pr', 'PR')}
				{field('only', 'Only', { placeholder: 'repo/slug' })}
				{field('depends_on', 'Depends on', { placeholder: '….job' })}
				{field('budget', 'Budget USD')}
				<label className="flex flex-col gap-1 text-sm">
					Prompt
					<textarea
						value={prompt}
						onChange={(e) => setPrompt(e.target.value)}
						rows={5}
						className="rounded-md border border-rule bg-night px-3 py-2"
					/>
				</label>
				<label className="flex items-center gap-2 text-sm">
					<input type="checkbox" checked={review} onChange={(e) => setReview(e.target.checked)} />
					Hold in inbox (--review)
				</label>
				<button
					type="submit"
					className="min-h-11 justify-self-start rounded-md bg-magenta px-5 font-semibold text-night"
					disabled={queue.isPending}
				>
					{queue.isPending ? 'Queuing…' : 'Queue'}
				</button>
			</form>
		</>
	);
}
