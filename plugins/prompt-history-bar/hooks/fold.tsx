import type { ClientModule } from 'claude-code'

type FoldProps = { folded: boolean }

// 3-cell toggle in the prompt footer: [-] while the bar shows, [+] while folded.
const Fold: ClientModule<FoldProps> = (props, surface) => {
  surface.onPointer(event => {
    if (event.type === 'down' && event.button === 'left') surface.post({ toggle: true })
  })
  return surface.elements.Text({
    children: props?.folded ? '[+]' : '[-]',
    dimColor: true,
  })
}

export default Fold
