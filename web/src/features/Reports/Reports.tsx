import { useQuery } from '@tanstack/react-query';
import { Link, useParams } from 'react-router-dom';

import { httpApi, reportKeys } from '@modules/core/api';
import { when } from '@modules/core/format/job';

export function Reports() {
	const { name: raw } = useParams();
	const name = raw ? decodeURIComponent(raw) : '';
	const list = useQuery({ queryKey: reportKeys.all, queryFn: httpApi.listReports });
	const one = useQuery({
		queryKey: reportKeys.one(name),
		queryFn: () => httpApi.getReport(name),
		enabled: Boolean(name),
		retry: false,
	});
	if (name) {
		return (
			<>
				<p className="mt-0">
					<Link to="/reports" className="text-magenta">
						← Reports
					</Link>
				</p>
				<h1 className="font-semibold text-3xl">{name}</h1>
				{one.isError ? (
					<output className="block">{one.error.message}</output>
				) : (
					<pre className="overflow-auto whitespace-pre-wrap rounded-md border border-rule bg-card p-3 font-mono text-sm">
						{one.data ?? '…'}
					</pre>
				)}
			</>
		);
	}
	const reports = list.data?.reports ?? [];
	return (
		<>
			<h1 className="mt-0 font-semibold text-3xl">Reports</h1>
			<p className="text-mute text-sm">Saved status reports in the queue directory.</p>
			{list.error && <output className="block border-bad border-l-4 bg-card px-4 py-3">{list.error.message}</output>}
			{reports.length === 0 && !list.error ? (
				<p className="text-mute">No reports yet.</p>
			) : (
				<ul className="m-0 list-none p-0">
					{reports.map((r) => (
						<li key={r.name} className="border-rule border-b py-2">
							<Link to={`/reports/${encodeURIComponent(r.name)}`} className="text-magenta">
								{r.name}
							</Link>
							<span className="ml-3 font-mono text-mute text-xs">
								{when(r.modified)} · {r.size} bytes
							</span>
						</li>
					))}
				</ul>
			)}
		</>
	);
}
