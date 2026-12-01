# Bundled export dependencies

These files are embedded in each HTML. npm and network access are not required to build or view a map once this folder has been copied.

| Asset | Version / source | Notice |
|---|---|---|
| `jspdf.umd.min.js` | jsPDF 4.2.1, npm distribution; [upstream](https://github.com/parallax/jsPDF) | `LICENSE.jspdf` |
| `svg2pdf.umd.min.js` | svg2pdf.js 2.7.0, npm distribution; [upstream and usage](https://github.com/yWorks/svg2pdf.js) | `LICENSE.svg2pdf` |
| `DejaVuSans.ttf`, `DejaVuSans-Bold.ttf` | DejaVu fonts shipped with the installed Matplotlib 3.11.1 distribution | `LICENSE_DEJAVU` |

The library files retain their license headers. HTML assembly removes source-map URL comments because source maps are not part of the offline figure. License notices are also embedded in the HTML, outside the visible figure.

The background in `../countries.geojson` is [Natural Earth's 1:110m country dataset](https://github.com/nvkelso/natural-earth-vector/blob/master/geojson/ne_110m_admin_0_countries.geojson), downloaded on 8 September 2026. It is a geographic background; model coordinates and topology come from the scenario's saved parameters.
