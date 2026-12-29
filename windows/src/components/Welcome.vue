<script setup lang="ts">
import { SquarePen, MessageSquareText } from 'lucide-vue-next'
import { ref, onMounted, onUnmounted } from 'vue'
defineEmits<{ create: []; verdict: [] }>()
const paused = ref(false)
function update() {
  paused.value = document.hidden || !document.hasFocus()
}
onMounted(() => {
  update()
  window.addEventListener('blur', update)
  window.addEventListener('focus', update)
  document.addEventListener('visibilitychange', update)
})
onUnmounted(() => {
  window.removeEventListener('blur', update)
  window.removeEventListener('focus', update)
  document.removeEventListener('visibilitychange', update)
})
function curve(t: number, front = true) {
  const r = t * t
  const p = (x: number, y: number) => 1200 - x + ' ' + (900 - y)
  return front
    ? 'M' +
        p(-100, 108 + 219 * t) +
        ' C' +
        p(115 - 110 * t, 60 + 350 * t) +
        ' ' +
        p(230 + 55 * t, 306 - 251 * t) +
        ' ' +
        p(465 - 117 * t, 252 - 130 * r) +
        ' C' +
        p(719 - 289 * t, 192 - 249 * r + 251 * t) +
        ' ' +
        p(905 + 135 * t, -52 + 126 * t) +
        ' ' +
        p(1300, 95 + 235 * t)
    : 'M' +
        p(-100, 190 - 125 * t) +
        ' C' +
        p(120, 30 + 380 * t) +
        ' ' +
        p(180 + 74 * t, -15 + 130 * t) +
        ' ' +
        p(385 + 126 * t, 150 + 8 * t) +
        ' C' +
        p(704 + 98 * t, 414 - 185 * t) +
        ' ' +
        p(923 + 40 * t, 35 + 280 * t) +
        ' ' +
        p(1300, 66 - 148 * t)
}
function layers(count: number, front: boolean) {
  return Array.from({ length: count + 1 }, (_, i) => ({
    d: curve(i / count, front),
    opacity: (front ? 0.35 : 0.18) * (0.33 + 0.67 * (1 - i / count) ** 1.4),
  }))
}
const back = layers(11, false)
const front = layers(21, true)
const trace = ref<SVGPathElement>()
const dots = ref<{ x: number; y: number }[]>([])
onMounted(() => {
  const path = trace.value!
  dots.value = [0.22, 0.49, 0.69].map((x) => path.getPointAtLength(path.getTotalLength() * x))
})
</script>
<template>
  <div class="welcome" :class="{ paused }">
    <div class="light"></div>
    <svg viewBox="0 0 1200 900" preserveAspectRatio="none" fill="none" aria-hidden="true">
      <g class="back" stroke="var(--wave-back)">
        <path v-for="(l, i) in back" :key="i" :d="l.d" :opacity="l.opacity" />
      </g>
      <g class="front" stroke="var(--accent)">
        <path v-for="(l, i) in front" :key="i" :d="l.d" :opacity="l.opacity" />
        <path :d="curve(-0.054)" stroke="var(--gold)" opacity=".62" />
        <path ref="trace" :d="curve(-0.175)" stroke-dasharray="1 7" opacity=".6" />
        <g v-for="(p, i) in dots" :key="i">
          <path :d="'M' + p.x + ' 965 V' + (p.y - 44)" stroke-dasharray="2 4" opacity=".32" />
          <circle :cx="p.x" :cy="p.y" r="3.6" fill="var(--panel)" />
          <path :d="'M' + (p.x - 4) + ' ' + (p.y - 44) + 'h8'" opacity=".6" />
        </g>
      </g>
    </svg>
    <div class="intro">
      <img src="/brand/council-dark.svg" class="brand-dark" alt="Council" />
      <img src="/brand/council-light.svg" class="brand-light" alt="Council" />
      <div class="actions">
        <button class="primary" @click="$emit('create')" title="New chat (Ctrl+N)">
          <SquarePen :size="15" />New chat
        </button>
        <button class="secondary" @click="$emit('verdict')" title="Ask for a verdict (Ctrl+Shift+N)">
          <MessageSquareText :size="16" />Ask for a verdict
        </button>
      </div>
    </div>
  </div>
</template>
<style scoped>
.welcome {
  flex: 1;
  display: grid;
  position: relative;
  isolation: isolate;
  place-items: center;
  overflow: hidden;
  --wave-back: #62d4ee;
}
:root[data-theme='light'] .welcome {
  --wave-back: #075b8b;
}
.welcome > svg,
.light {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  z-index: -1;
}
.light {
  background:
    radial-gradient(ellipse 32% 40% at 78% 86%, #22ccb818, transparent),
    radial-gradient(ellipse 30% 40% at 20% 100%, #18699b24, transparent);
}
.back,
.front {
  will-change: transform;
  animation: flow 22s ease-in-out infinite alternate;
}
.front {
  animation-duration: 16s;
  animation-direction: alternate-reverse;
}
.paused g {
  animation-play-state: paused;
}
@keyframes flow {
  from {
    transform: translate(-22px, 2px);
  }
  to {
    transform: translate(14px, -14px);
  }
}
.intro {
  display: grid;
  justify-items: center;
  gap: 26px;
  transform: translateY(-8%);
}
.intro > img {
  width: 184px;
}
.actions {
  display: flex;
  gap: 12px;
}
</style>
