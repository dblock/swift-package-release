// Generates assets/logo.svg. Run from the repository root with `swift scripts/generate-logo.swift > assets/logo.svg`.
// The logo is a parcel lifting off with an arrow, in orange tones. It is original artwork, released under the project's MIT license.

let orange = "#f05138"
let light = "#ff8a3d"
let pale = "#ffb27a"
// Leaves a margin around the artwork, so it fills about as much of the canvas as the sibling projects' logos.
let scale = 0.78

print(
  """
  <svg xmlns="http://www.w3.org/2000/svg" width="256" height="256" viewBox="0 0 256 256" role="img" aria-labelledby="title">
    <title id="title">swift-package-release: a parcel with an arrow lifting off</title>
    <defs>
      <linearGradient id="box" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0" stop-color="\(light)"/>
        <stop offset="1" stop-color="\(orange)"/>
      </linearGradient>
    </defs>
    <g transform="translate(128 128) scale(\(scale)) translate(-128 -130)">
      <path d="M128 12 L190 88 H159 V140 H97 V88 H66 Z" fill="\(orange)"/>
      <rect x="40" y="152" width="176" height="76" rx="12" fill="url(#box)"/>
      <path d="M40 182 H216" stroke="#fff" stroke-width="8"/>
      <path d="M72 244 H184" stroke="\(pale)" stroke-width="8" stroke-linecap="round"/>
    </g>
  </svg>
  """)
