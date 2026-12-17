export default {
	singleQuote: true,
	printWidth: 125,
	useTabs: true,
	tabWidth: 2,
	semi: true,
	importOrder: ['<THIRD_PARTY_MODULES>', '^[./]'],
	importOrderSeparation: true,
	importOrderSortSpecifiers: true,
	importOrderParserPlugins: ['typescript', 'jsx'],
	endOfLine: 'auto',
	plugins: ['@prettier/plugin-oxc', '@trivago/prettier-plugin-sort-imports'],
};
