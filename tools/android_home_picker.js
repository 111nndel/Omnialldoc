// The editor toolbar also has a Home label. Wait for workspace navigation
// before tapping the Home card, including after Back from a live editor.
module.exports = function homePicker({pkg, waitFor, tap, nodes, rect, command, pause}) {
  return async function openPicker(kind) {
    await waitFor(n => n.package === pkg && n.label.split('\n')[0] === 'Files', 'Workspace navigation');
    tap(await waitFor(n => n.package === pkg && n.label.split('\n')[0] === 'Home', 'Home'));
    for (let attempt = 0; attempt < 6; attempt++) {
      const visible = nodes();
      const card = visible.find(n => n.label === 'Open a file from this device');
      if (card && rect(card).h > 110 && card.enabled !== 'false') {
        tap(card);
        await waitFor('Which file would you like to open?');
        tap(await waitFor(n => n.label.split('\n')[0] === kind, kind));
        await pause(500);
        return;
      }
      // Quick access follows the search box and precedes recent files.
      const nearTop = visible.some(n => n.label === 'Quick access');
      command(['shell', 'input', 'swipe', '540', nearTop ? '1700' : '850',
               '540', nearTop ? '1100' : '1850', '350']);
      await pause(250);
    }
    throw Error('Open file card missing or disabled on Home');
  };
};
