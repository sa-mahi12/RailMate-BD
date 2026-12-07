// Figma development plugin: place a generated RailMate BD diagram page on the
// canvas as editable vector layers.
//
// The diagram is generated, never hand-drawn:
//   python scripts/generate_erd.py   ->  docs/architecture/erd.svg
// Pick that file in the plugin UI. This script only imports what it is given;
// it does not read the repository or the network.

figma.showUI(__html__, { width: 380, height: 320, title: 'RailMate ERD import' });

figma.ui.onmessage = async (message) => {
  if (!message || message.type !== 'import') return;
  const svg = String(message.svg || '');
  const name = String(message.name || 'RailMate ERD');

  if (!svg.trim().startsWith('<svg')) {
    const text = 'That file is not an SVG. Run python scripts/generate_erd.py first.';
    figma.notify(text);
    figma.ui.postMessage({ type: 'error', message: text });
    return;
  }

  try {
    const node = figma.createNodeFromSvg(svg);
    node.name = name;
    figma.currentPage.appendChild(node);
    node.x = 0;
    node.y = 0;
    figma.currentPage.selection = [node];
    figma.viewport.scrollAndZoomIntoView([node]);
    figma.notify('Imported ' + name + '. Ungroup to edit individual tables.');
    // The UI plays its chime on this message, so the sound means "it landed",
    // not "a file was chosen".
    figma.ui.postMessage({ type: 'done', name: name });
  } catch (error) {
    const text = 'Import failed: ' + String(error && error.message ? error.message : error);
    figma.notify(text);
    figma.ui.postMessage({ type: 'error', message: text });
  }
};
