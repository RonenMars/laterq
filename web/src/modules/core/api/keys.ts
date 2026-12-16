export const jobKeys = {
	all: ['jobs'] as const,
	log: (name: string) => ['jobs', name, 'log'] as const,
};

export const activityKeys = { all: ['activity'] as const };
export const reportKeys = {
	all: ['reports'] as const,
	one: (name: string) => ['reports', name] as const,
};
export const worktreeKeys = { all: ['worktrees'] as const };
