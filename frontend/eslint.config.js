import js from '@eslint/js'
import vue from 'eslint-plugin-vue'
import tseslint from 'typescript-eslint'
import globals from 'globals'
export default [
  { ignores: ['dist/**','node_modules/**','playwright-report/**','test-results/**'] },
  js.configs.recommended, ...tseslint.configs.recommended, ...vue.configs['flat/recommended'],
  { files: ['**/*.vue'], languageOptions: { parserOptions: { parser: tseslint.parser, extraFileExtensions: ['.vue'] } } },
  { files: ['**/*.{ts,vue}'], languageOptions: { globals: { ...globals.browser, ...globals.node } }, rules: { 'vue/multi-word-component-names': 'off' } },
]
