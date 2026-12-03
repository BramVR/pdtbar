// Each callout's `y` is the percent down this exact image where its row sits, and `captionY` is
// where the figure caption starts, below the last callout. Re-measure them when the capture is replaced.
export const menuCapture = {
  file: "pdtbar-menu.png",
  width: 780,
  height: 1438,
  displayWidth: 390,
  captionY: 83,
  callouts: [
    { label: "calloutSummary", y: 5.9, tone: "accent" },
    { label: "calloutQuiet", y: 20.0, tone: "accent" },
    { label: "calloutConcentration", y: 34.8, tone: "accent" },
    { label: "calloutIncome", y: 56.0, tone: "income" },
    { label: "calloutMovers", y: 66.1, tone: "accent" },
    { label: "calloutPrices", y: 77.3, tone: "accent" },
  ],
};
