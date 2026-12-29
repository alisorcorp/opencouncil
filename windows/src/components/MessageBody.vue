<script setup lang="ts">
import { computed } from 'vue'
import { renderReply } from '../lib/markdown'

const props = withDefaults(
  defineProps<{
    text: string
    members?: readonly string[]
    messageCount?: number
  }>(),
  { members: () => [], messageCount: 0 },
)

const emit = defineEmits<{
  link: [href: string]
  reveal: [path: string]
  reference: [position: number]
}>()

const markup = computed(() =>
  renderReply(props.text, props.members, props.text.includes('[#') ? props.messageCount : 0),
)

function activate(event: MouseEvent) {
  if (!(event.target instanceof HTMLElement)) return
  const control = event.target.closest<HTMLButtonElement>(
    'button[data-url], button[data-file], button[data-reference]',
  )
  if (!control) return
  if (control.dataset.url) emit('link', control.dataset.url)
  else if (control.dataset.file) emit('reveal', control.dataset.file)
  else if (control.dataset.reference) emit('reference', Number(control.dataset.reference))
}
</script>

<template>
  <div class="message-body" @click="activate" v-html="markup"></div>
</template>

<style scoped>
.message-body {
  min-width: 0;
  font-size: 14px;
  line-height: 1.53;
  overflow-wrap: anywhere;
  user-select: text;
}

.message-body :deep(> :first-child) {
  margin-top: 0;
}
.message-body :deep(> :last-child) {
  margin-bottom: 0;
}
.message-body :deep(p),
.message-body :deep(ul),
.message-body :deep(ol),
.message-body :deep(blockquote),
.message-body :deep(pre),
.message-body :deep(.md-table) {
  margin: 0.75em 0;
}

.message-body :deep(h1),
.message-body :deep(h2),
.message-body :deep(h3),
.message-body :deep(h4),
.message-body :deep(h5),
.message-body :deep(h6) {
  margin: 1.15em 0 0.4em;
  font-size: 1em;
  font-weight: 720;
  line-height: 1.3;
}

.message-body :deep(h1) {
  font-size: 1.32em;
}
.message-body :deep(h2) {
  font-size: 1.16em;
}

.message-body :deep(ul),
.message-body :deep(ol) {
  padding-inline-start: 1.5em;
}
.message-body :deep(li + li) {
  margin-top: 0.25em;
}
.message-body :deep(li > ul),
.message-body :deep(li > ol) {
  margin: 0.24em 0;
}

.message-body :deep(blockquote) {
  padding-inline-start: 0.8em;
  border-inline-start: 2px solid currentColor;
  opacity: 0.85;
}

.message-body :deep(hr) {
  border: 0;
  border-top: 1px solid var(--border);
}

.message-body :deep(code) {
  background: var(--md-code, var(--field));
  border-radius: 4px;
  font-family: 'Cascadia Code', 'SFMono-Regular', Consolas, monospace;
  font-size: 0.91em;
  padding: 0.12em 0.3em;
}

.message-body :deep(pre),
.message-body :deep(.md-table) {
  max-width: 100%;
  overflow-x: auto;
  overscroll-behavior-inline: contain;
  border: 1px solid var(--md-border, var(--border));
  border-radius: 9px;
}

.message-body :deep(pre) {
  background: var(--md-code, var(--field));
  padding: 10px 12px;
}

.message-body :deep(pre > code) {
  padding: 0;
  background: transparent;
}
.message-body :deep(table) {
  border-collapse: collapse;
  min-width: 100%;
  width: max-content;
}
.message-body :deep(th),
.message-body :deep(td) {
  border-bottom: 1px solid var(--md-border, var(--border));
  padding: 0.42em 0.7em;
}
.message-body :deep(th) {
  background: var(--md-code, var(--field));
  font-weight: 680;
}
.message-body :deep(tbody tr:last-child td) {
  border-bottom: 0;
}

.message-body :deep(.md-link),
.message-body :deep(.md-reference) {
  display: inline;
  margin: 0;
  padding: 0;
  border: 0;
  background: none;
  color: var(--md-link, var(--accent));
  cursor: pointer;
  font: inherit;
  overflow-wrap: anywhere;
  text-align: start;
}

.message-body :deep(.md-reference) {
  font-size: 0.88em;
  font-weight: 650;
  white-space: nowrap;
}
.message-body :deep(.md-mention) {
  color: var(--md-link, var(--accent));
  font-weight: 610;
}
.message-body :deep(.md-link:hover),
.message-body :deep(.md-reference:hover) {
  text-decoration: underline;
  text-underline-offset: 0.16em;
}
</style>
