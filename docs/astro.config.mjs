// @ts-check
import { readFileSync } from 'node:fs';
import starlight from '@astrojs/starlight';
import { ExpressiveCodeTheme } from '@astrojs/starlight/expressive-code';
import { defineConfig } from 'astro/config';
import starlightSidebarTopics from 'starlight-sidebar-topics';
import starlightTypeDoc, { createStarlightTypeDocPlugin, typeDocSidebarGroup } from 'starlight-typedoc';

// `@wardrik/sdk/ai` has a reference of its own, so the SDK reference's URLs stay as they are.
const [starlightAiSdkTypeDoc, aiSdkSidebarGroup] = createStarlightTypeDocPlugin();

// python-reference.py and ruby-reference.rb write these pages. The reference's own page lists the types.
const pythonSdkSidebarGroup = {
	label: 'Python SDK',
	collapsed: true,
	items: [
		{ label: 'Overview', slug: 'sdk/python/readme' },
		{ label: 'wardrik.ai', slug: 'sdk/python/ai' },
		{ label: 'All classes and types', slug: 'sdk/python/globals' },
		{ label: 'Classes', collapsed: true, items: [{ autogenerate: { directory: 'sdk/python/classes' } }] },
	],
};

const rubySdkSidebarGroup = {
	label: 'Ruby SDK',
	collapsed: true,
	items: [
		{ label: 'Overview', slug: 'sdk/ruby/readme' },
		{ label: 'All classes', slug: 'sdk/ruby/globals' },
		{ label: 'Classes', collapsed: true, items: [{ autogenerate: { directory: 'sdk/ruby/classes' } }] },
	],
};

// Code sits on one dark ground, in light and dark alike.
const terminal = ExpressiveCodeTheme.fromJSONString(
	readFileSync(new URL('./src/styles/terminal-theme.json', import.meta.url), 'utf-8'),
);

export default defineConfig({
	site: 'https://docs.wardrik.tech',
	// Flags such as --node stay two hyphens, not a dash.
	markdown: { smartypants: false },
	integrations: [
		starlight({
			title: 'Wardrik',
			description: 'The open-source server for running agents. Install it once, and connect from any app.',
			head: [
				{
					tag: 'script',
					attrs: {
						async: true,
						src: 'https://m.gotmode.net/ab6964/v2mq4b.js',
						'data-key': 'mpk_Ecd7vH5-F5Y4SqdAWCWcQ2Ex',
					},
				},
			],
			components: {
				SiteTitle: './src/components/SiteTitle.astro',
				Hero: './src/components/HomeHero.astro',
				Footer: './src/components/Footer.astro',
			},
			customCss: ['./src/styles/brand.css'],
			expressiveCode: {
				themes: [terminal],
				useStarlightUiThemeColors: false,
				// A command is code like any other: no terminal window around it.
				defaultProps: { frame: 'code' },
				styleOverrides: {
					borderRadius: '8px',
					borderColor: '#23272e',
					codeFontFamily: "'Geist Mono', ui-monospace, monospace",
					codeFontSize: '0.84375rem',
					// Line markers in the brand's state colours: Ember for a call that
					// waits on a person, green for done, red for stopped.
					textMarkers: {
						markBackground: '#fb8a4b24',
						markBorderColor: '#fb8a4b',
						insBackground: '#6ccb8e1f',
						insBorderColor: '#6ccb8e',
						delBackground: '#f38b821f',
						delBorderColor: '#f38b82',
					},
					uiFontFamily: "'Geist Sans', system-ui, sans-serif",
					frames: {
						shadowColor: 'transparent',
						frameBoxShadowCssValue: 'none',
						editorTabBarBackground: '#0f1115',
						editorActiveTabBackground: '#0f1115',
						editorActiveTabForeground: '#9aa3ae',
						editorActiveTabIndicatorBottomColor: 'transparent',
						editorTabBarBorderBottomColor: '#22262d',
					},
				},
			},
			social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/wardrik-dev/wardrik' }],
			editLink: { baseUrl: 'https://github.com/wardrik-dev/wardrik/edit/main/docs/' },
			// Three topics, each with a sidebar of its own, and Cloud, a site of its own; the header shows them as tabs.
			plugins: [
				starlightSidebarTopics(
					[
						{
							label: 'Docs',
							link: '/getting-started/install/',
							items: [
								{
									label: 'Get started',
									items: [
										{ label: 'Install', slug: 'getting-started/install' },
										{ label: 'Quickstart', slug: 'getting-started/quickstart' },
										{ label: 'Connect your app', slug: 'getting-started/connect-your-app' },
									],
								},
								{
									label: 'Concepts',
									collapsed: true,
									items: [
										'concepts/agents',
										'concepts/policy',
										'concepts/approvals',
										'concepts/suggestions',
										'concepts/outside-content',
										'concepts/budgets',
										'concepts/events',
										'concepts/files-and-memory',
										'concepts/knowledge',
									],
								},
								{
									label: 'Build',
									collapsed: true,
									items: [
										'build/assistant',
										'build/packs',
										'build/mcp',
										'build/harnesses',
										'build/computers',
										'build/apis',
										'build/web-search',
										'build/accounts',
										'build/vault',
										'build/slack',
										'build/discord',
										'build/telegram',
										{
											label: 'Tools in your app',
											collapsed: true,
											items: ['build/tool-workers', 'build/first-tool', 'build/write-tools', 'build/host-tools', 'build/http-workers'],
										},
										'build/http-api',
										'build/ai-sdk',
										'build/check-answers',
										'build/listen',
										'build/triggers',
										'build/workflows',
										'build/skills',
										'build/delegation',
										'build/notices',
									],
								},
								{ label: 'Run', collapsed: true, items: [{ autogenerate: { directory: 'run' } }] },
							],
						},
						{
							label: 'Examples',
							link: '/examples/',
							items: [
								{ label: 'Overview', slug: 'examples' },
								// Each group fills itself from its folder, so adding an example is adding a file.
								{ label: 'Incident response', collapsed: true, items: [{ autogenerate: { directory: 'examples/team' } }] },
								{ label: 'Team administration', collapsed: true, items: [{ autogenerate: { directory: 'examples/enterprise' } }] },
								{ label: 'Support and bookkeeping', collapsed: true, items: [{ autogenerate: { directory: 'examples/business' } }] },
								{ label: 'Personal automation', collapsed: true, items: [{ autogenerate: { directory: 'examples/you' } }] },
								{ label: 'Test the guarantees', collapsed: true, items: ['examples/pull-the-plug', 'examples/hijack-me'] },
							],
						},
						{
							id: 'reference',
							label: 'Reference',
							link: '/reference/cli/',
							items: [{ autogenerate: { directory: 'reference' } }, typeDocSidebarGroup, aiSdkSidebarGroup, pythonSdkSidebarGroup, rubySdkSidebarGroup],
						},
						{ label: 'Cloud', link: 'https://cloud.wardrik.tech' },
					],
					// The SDK reference's index pages are in no sidebar, but in this topic.
					{ exclude: ['/'], topics: { reference: ['/sdk/**'] } },
				),
				// The TypeScript SDK's reference, written from its doc comments on each
				// build. Its dependencies are not installed here, so types it imports
				// show by name, and TypeDoc does not check the program. Constructors the
				// client calls are @internal.
				starlightTypeDoc({
					entryPoints: ['../sdk/typescript/src/index.ts'],
					tsconfig: '../sdk/typescript/tsconfig.json',
					output: 'sdk/typescript',
					sidebar: { label: 'TypeScript SDK', collapsed: true },
					typeDoc: {
						name: 'TypeScript SDK',
						readme: '../sdk/typescript/README.md',
						plugin: ['./typedoc-readme.mjs'],
						useCodeBlocks: true,
						parametersFormat: 'table',
						interfacePropertiesFormat: 'table',
						sort: ['source-order'],
						disableSources: true,
						skipErrorChecking: true,
						excludeExternals: true,
						excludeInternal: true,
					},
				}),
				starlightAiSdkTypeDoc({
					entryPoints: ['../sdk/typescript/src/ai.ts'],
					tsconfig: '../sdk/typescript/tsconfig.json',
					output: 'sdk/typescript-ai',
					sidebar: { label: '@wardrik/sdk/ai', collapsed: true },
					typeDoc: {
						name: '@wardrik/sdk/ai',
						readme: 'none',
						useCodeBlocks: true,
						parametersFormat: 'table',
						interfacePropertiesFormat: 'table',
						sort: ['source-order'],
						disableSources: true,
						skipErrorChecking: true,
						excludeExternals: true,
						excludeInternal: true,
					},
				}),
			],
		}),
	],
});
