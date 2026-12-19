// The clip covers [01:30, 02:15). A cue starting at the end falls outside it.
const slider = document.getElementById('cue');
const original = document.getElementById('original');
const retimed = document.getElementById('retimed');

function clockTime(seconds) {
  return [Math.floor(seconds / 60), seconds % 60]
    .map(value => String(value).padStart(2, '0')).join(':');
}

function showTime() {
  const time = slider.valueAsNumber;
  const offset = time - Number(slider.min);
  const beyond = document.documentElement.lang === 'en' ? 'End' : '已结束';
  original.textContent = clockTime(time);
  retimed.textContent = time < Number(slider.max) ? clockTime(offset) : beyond;
  slider.setAttribute('aria-valuetext', original.textContent + ' → ' + retimed.textContent);
}

slider.addEventListener('input', showTime);
showTime();
document.getElementById('scrubber').hidden = false;
