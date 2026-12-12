import eslint from '@eslint/js';
import tseslint from 'typescript-eslint';

export default tseslint.config(
  eslint.configs.recommended,
  {
    files: [ '**/*.ts' ],
    extends: [ tseslint.configs.recommendedTypeChecked ],
    languageOptions: {
      parserOptions: {
        project: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
  },
  {
    ignores: [ 'node_modules/', 'coverage/', 'eslint.config.js' ],
  },
);
