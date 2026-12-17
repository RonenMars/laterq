import { NavLink, Outlet } from 'react-router-dom';

const links = [
	{ to: '/', label: 'Board', end: true },
	{ to: '/new', label: 'Queue', end: false },
	{ to: '/chains', label: 'Chains', end: false },
	{ to: '/activity', label: 'Activity', end: false },
	{ to: '/reports', label: 'Reports', end: false },
];

export function Layout() {
	return (
		<>
			<a href="#main" className="skip">
				Skip to board
			</a>
			<aside className="flex shrink-0 flex-col gap-6 border-rule border-b bg-card p-4 md:w-56 md:border-r md:border-b-0">
				<NavLink to="/" className="flex items-center gap-3 text-ink no-underline">
					<img src="/laterq.png" alt="" width={48} height={27} className="h-10 w-auto rounded-sm" />
					<span className="flex min-w-0 flex-col">
						<span className="font-semibold text-lg tracking-tight">laterq</span>
						<span className="font-mono text-mute text-xs">schedule → dispatch</span>
					</span>
				</NavLink>
				<nav aria-label="Main">
					<ul className="flex gap-1 md:flex-col">
						{links.map((l) => (
							<li key={l.to}>
								<NavLink
									to={l.to}
									end={l.end}
									className={({ isActive }) =>
										`block rounded-md px-3 py-2 no-underline ${isActive ? 'bg-night text-lime' : 'text-ink hover:bg-night/60'}`
									}
								>
									{l.label}
								</NavLink>
							</li>
						))}
					</ul>
				</nav>
			</aside>
			<main id="main" className="min-w-0 flex-1 overflow-auto p-4 md:p-6">
				<Outlet />
			</main>
		</>
	);
}
