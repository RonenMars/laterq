import { createBrowserRouter } from 'react-router-dom';

import { Activity } from '@features/Activity';
import { Board } from '@features/Board';
import { Chains } from '@features/Chains';
import { Job } from '@features/Job';
import { Queue } from '@features/Queue';
import { Reports } from '@features/Reports';

import { Layout } from './Layout';

export const router = createBrowserRouter([
	{
		path: '/',
		element: <Layout />,
		children: [
			{ index: true, element: <Board /> },
			{ path: 'new', element: <Queue /> },
			{ path: 'activity', element: <Activity /> },
			{ path: 'chains', element: <Chains /> },
			{ path: 'reports', element: <Reports /> },
			{ path: 'reports/:name', element: <Reports /> },
			{ path: 'jobs/:name', element: <Job /> },
		],
	},
]);
