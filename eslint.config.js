import markdown from "@eslint/markdown";
import links from "eslint-plugin-markdown-links";
import unlinked from "eslint-plugin-markdown-links-unlinked";
import preferences, { resources } from "eslint-plugin-markdown-preferences";
import paragraph from "eslint-plugin-markdown-preferences-paragraph";
import proseSpellcheck from "eslint-plugin-prose-spellcheck";

export default [
  {
    ignores: ["node_modules/**", ".build/**"],
  },
  {
    files: ["**/*.md"],
    plugins: {
      markdown,
      "markdown-links": links,
      "markdown-links-unlinked": unlinked,
      "markdown-preferences": preferences,
      paragraph,
      "prose-spellcheck": proseSpellcheck,
    },
    language: "markdown/gfm",
    rules: {
      ...markdown.configs.recommended[0].rules,
      ...links.configs.recommended.rules,
      ...preferences.configs.standard.rules,
      // Every page must be reachable from the README, or be an entry point that readers or agents open directly.
      "markdown-links-unlinked/no-unlinked-pages": ["error", { roots: ["README.md", "AGENTS.md"] }],
      "markdown/no-duplicate-headings": "error",
      "markdown/no-bare-urls": "error",
      "markdown-preferences/no-heading-trailing-punctuation": "error",
      "markdown-preferences/table-pipe-alignment": "off",
      "markdown-preferences/heading-casing": ["error", {
        style: "Title Case",
        preserveWords: [...resources.defaultPreserveWords, "CI", "PR", "PRs", "README", "SBOM", "macOS", "CocoaPods", "GitHub", "swift-package-release"],
      }],
      // Its fix turns relative links such as [DESIGN](DESIGN.md) into <DESIGN.md>, which GitHub does not link.
      "markdown-preferences/prefer-autolinks": "off",
      "paragraph/wrap": ["error", { width: "nowrap" }],
      "prose-spellcheck/spellcheck": ["error", {
        dictionaries: ["@cspell/dict-en_us", "@cspell/dict-software-terms", "./.spellcheck.txt"],
        baseDir: import.meta.dirname,
      }],
    },
  },
];
