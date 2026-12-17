import { Link } from 'react-router-dom';

import { useJobs } from '@features/Board';
import { chains, shortName, stoppedAt, when } from '@modules/core/format/job';

export function Chains() {
	const { data, error } = useJobs();
	const all = chains(data?.jobs ?? []);
	return (
		<>
			<h1 className="mt-0 font-semibold text-3xl">Chains</h1>
			<p className="text-mute text-sm">Jobs linked by depends-on, first step on top. Only jobs in the last-day list show.</p>
			{error && <output className="block border-bad border-l-4 bg-card px-4 py-3">{error.message}</output>}
			{all.length === 0 && !error && <p className="text-mute">No chains.</p>}
			{all.map((chain) => {
				const stop = stoppedAt(chain);
				return (
					<section key={chain[0].name} className="mb-6 rounded-md bg-card p-3">
						<h2 className="mt-0 mb-2 font-semibold text-lg">
							{shortName(chain[0].name)}
							{chain[0].repo ? <span className="ml-2 font-mono text-mute text-sm">{chain[0].repo}</span> : null}
						</h2>
						{stop && <p className="mt-0 text-bad text-sm">Stopped at {shortName(stop)}</p>}
						<ol className="m-0 pl-6">
							{chain.map((j) => (
								<li key={j.name} className={`py-1 ${j.name === stop ? 'text-bad' : ''}`}>
									<Link to={`/jobs/${encodeURIComponent(j.name)}`} className="font-mono text-magenta text-sm">
										{shortName(j.name)}
									</Link>
									<span className="ml-2 font-mono text-mute text-xs">
										{j.pile} · {j.kind} · {when(j.due)}
									</span>
								</li>
							))}
						</ol>
					</section>
				);
			})}
		</>
	);
}
