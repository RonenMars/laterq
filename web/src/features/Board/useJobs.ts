import { useQuery } from '@tanstack/react-query';

import { httpApi, jobKeys } from '@modules/core/api';

export const useJobs = () =>
	useQuery({
		queryKey: jobKeys.all,
		queryFn: httpApi.listJobs,
		refetchInterval: () => (document.visibilityState === 'hidden' ? false : 10_000),
	});
