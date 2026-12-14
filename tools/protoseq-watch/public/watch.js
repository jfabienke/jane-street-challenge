const video = document.querySelector("video");
const play = document.querySelector("#play");
const chapters = document.querySelectorAll("nav button");
const copy = document.querySelector("#copy");

// Keep native controls available if JavaScript or clipboard access is disabled.
play.hidden = false;
play.onclick = () => video.play();
video.onplay = () => { play.hidden = true; };
video.onended = () => { play.hidden = false; };
document.querySelector("nav").hidden = false;
for (const chapter of chapters) {
  chapter.onclick = () => {
    video.currentTime = Number(chapter.dataset.time);
    video.play();
  };
}
video.ontimeupdate = () => {
  let active;
  for (const chapter of chapters) {
    if (video.currentTime >= Number(chapter.dataset.time)) active = chapter;
    chapter.removeAttribute("aria-current");
  }
  active?.setAttribute("aria-current", "time");
};

if (navigator.clipboard) {
  copy.hidden = false;
  copy.onclick = async () => {
    const url = document.querySelector("link[rel=canonical]").href;
    try {
      await navigator.clipboard.writeText(url);
      copy.querySelector("span").textContent = "Copied";
      setTimeout(() => { copy.querySelector("span").textContent = "Copy link"; }, 1800);
    } catch {
      window.prompt("Copy the video link", url);
    }
  };
}
