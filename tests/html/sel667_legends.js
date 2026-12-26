// The rendered legend of a fieldset (HTML 15.3.12, "The fieldset and legend elements"; GitHub #1432): it stands on the border, is as wide as what is in it, and takes no room in the
// contents, whose container has the `display` of the fieldset. (tests/html/sel667_legends_test.zig; a browser runs it behind sel667_shared_rules.js, on Linux.)
//
// A row is as those there: its name, a page, and where each element of it is. Chrome 160, Firefox 162 and Safari 27.3 have them all, but for what a row says of one of them ("C:", "F:",
// "S:"). Where they differ, the answer is the specification's: a legend's margins are a part of the room that it takes, over the border and under it, and `text-align` does not move it.
globalThis.legendRows = [
  ['plain', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['no legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | div 15,15 570x20 | all 50'],
  ['default styles', '<fieldset><legend>XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 2,0 596x57.6 | legend 16,0 23.3x20 | div 16,25.6 568x20 | all 57.6'],
  ['default styles, no contents', '<fieldset><legend>XX</legend></fieldset>', 'fieldset 2,0 596x37.6 | legend 16,0 23.3x20 | all 37.6'],
  ['nothing in it', '<fieldset style="margin:0; padding:10px; border:5px solid"></fieldset>', 'fieldset 0,0 600x30 | all 30'],
  ['an empty legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0"></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,2.5 0x0 | div 15,15 570x20 | all 50'],
  ['a border higher than the legend', '<fieldset style="margin:0; padding:10px; border:5px solid; border-width:40px 5px 5px"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | legend 15,10 19.3x20 | div 15,50 570x20 | all 85'],
  ['no border', '<fieldset style="margin:0; padding:10px; border:5px solid; border:0"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x60 | legend 10,0 19.3x20 | div 10,30 580x20 | all 60'],
  ['margins of the legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin: 7px 9px 3px 4px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x75 | legend 19,7 19.3x20 | div 15,40 570x20 | all 75', 'C: fieldset 0,0 600x68 | legend 19,0 19.3x20 | div 15,33 570x20 | all 68. S: fieldset 0,7 600x68 | legend 19,7 19.2x20 | div 15,40 570x20 | all 75.'],
  ['margins, a high border', '<fieldset style="margin:0; padding:10px; border:5px solid; border-top-width:40px"><legend style="padding:0; margin: 7px 9px 3px 4px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | legend 19,10 19.3x20 | div 15,50 570x20 | all 85', 'S: fieldset 0,7 600x85 | legend 19,17 19.2x20 | div 15,57 570x20 | all 92.'],
  ['margins that make it higher than the border', '<fieldset style="margin:0; padding:10px; border:5px solid; border-top-width:24px"><legend style="padding:0; margin: 7px 0 3px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x75 | legend 15,7 19.3x20 | div 15,40 570x20 | all 75', 'C: fieldset 0,0 600x70 | legend 15,2 19.3x20 | div 15,35 570x20 | all 70. S: fieldset 0,7 600x70 | legend 15,9 19.2x20 | div 15,42 570x20 | all 77.'],
  ['negative margins', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin: -7px 0 -5px -20px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x53 | legend -5,-7 19.3x20 | div 15,18 570x20 | all 53', 'C: fieldset 0,0 600x60 | legend -5,0 19.3x20 | div 15,25 570x20 | all 60. S: fieldset 0,0 600x60 | legend -5,0 19.2x20 | div 15,25 570x20 | all 60.'],
  ['its padding and border', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding: 3px 4px; border: 2px solid">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x75 | legend 15,0 31.3x30 | div 15,40 570x20 | all 75'],
  ['align=left', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=left style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['align=center', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=center style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 290.4,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['align=right', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=right style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 565.7,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self start', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:start">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self center', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:center">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self end', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:end">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self right', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:right">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self stretch', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:stretch">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['justify-self normal', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; justify-self:normal">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['text-align right of the fieldset', '<fieldset style="margin:0; padding:10px; border:5px solid; text-align:right"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65', 'C: fieldset 0,0 600x65 | legend 565.7,0 19.3x20 | div 15,30 570x20 | all 65. S: fieldset 0,0 600x65 | legend 565.8,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['automatic margins', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin: 0 auto">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 290.4,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['an automatic left margin', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin-left: auto">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 565.7,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['rtl', '<fieldset style="margin:0; padding:10px; border:5px solid; direction:rtl"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 565.7,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['rtl, align=left', '<fieldset style="margin:0; padding:10px; border:5px solid; direction:rtl"><legend align=left style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a width', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; width:100px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 100x20 | div 15,30 570x20 | all 65'],
  ['a width of half', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; width:50%">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 285x20 | div 15,30 570x20 | all 65'],
  ['a height', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; height:50px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x95 | legend 15,0 19.3x50 | div 15,60 570x20 | all 95'],
  ['a long text', '<fieldset style="margin:0; padding:10px; border:5px solid; width:60px"><legend style="padding:0">XX XXXX XXX XXXXXXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 107.1x105 | legend 15,0 77.1x60 | div 15,70 77.1x20 | all 105'],
  ['too long a word', '<fieldset style="margin:0; padding:10px; border:5px solid; width:60px; min-width:0"><legend style="padding:0">XXXXXXXXXXXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 90x65 | legend 15,0 125.2x20 | div 15,30 60x20 | all 65'],
  ['the legend second', '<fieldset style="margin:0; padding:10px; border:5px solid"><div style="height:20px"></div><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | div 15,30 570x20 | legend 15,0 19.3x20 | div 15,50 570x20 | all 85'],
  ['text before the legend', '<fieldset style="margin:0; padding:10px; border:5px solid">one <legend style="padding:0">XX</legend>two</fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | all 65', 'S: fieldset 0,0 600x85 | legend 15,0 19.2x20 | all 85.'],
  ['two legends', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><legend style="padding:0">YYY</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | legend 15,0 19.3x20 | legend 15,30 570x20 | div 15,50 570x20 | all 85', 'S: fieldset 0,0 600x85 | legend 15,0 19.2x20 | legend 15,30 28.8x20 | div 15,50 570x20 | all 85.'],
  ['a floated legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; float:left">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,15 19.3x20 | div 15,15 570x20 | all 50'],
  ['a floated one, then another', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; float:left">XX</legend><legend style="padding:0">YYY</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,30 19.3x20 | legend 15,0 28.9x20 | div 15,30 570x20 | all 65'],
  ['an absolute legend', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0; position:absolute">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,15 19.3x20 | div 15,15 570x20 | all 50'],
  ['a relative legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; position:relative; top:4px; left:6px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 21,4 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend in a div', '<fieldset style="margin:0; padding:10px; border:5px solid"><div><legend style="padding:0">XX</legend></div><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x70 | div 15,15 570x20 | legend 15,15 570x20 | div 15,35 570x20 | all 70', 'S: fieldset 0,0 600x70 | div 15,15 570x20 | legend 15,15 19.2x20 | div 15,35 570x20 | all 70.'],
  ['a legend in contents', '<fieldset style="margin:0; padding:10px; border:5px solid"><div style="display:contents"><legend style="padding:0">XX</legend></div><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | div 0,0 0x0 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend that is not shown', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="display:none">XX</legend><legend style="padding:0">Y</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 0,0 0x0 | legend 15,0 9.6x20 | div 15,30 570x20 | all 65'],
  ['a height of the fieldset', '<fieldset style="margin:0; padding:10px; border:5px solid; height:100px"><legend style="padding:0">XX</legend><div style="height:50%"></div></fieldset>', 'fieldset 0,0 600x130 | legend 15,0 19.3x20 | div 15,30 570x42.5 | all 130'],
  ['a height, border-box', '<fieldset style="margin:0; padding:10px; border:5px solid; height:100px; box-sizing:border-box"><legend style="padding:0">XX</legend><div style="height:50%"></div></fieldset>', 'fieldset 0,0 600x100 | legend 15,0 19.3x20 | div 15,30 570x27.5 | all 100'],
  ['a least height', '<fieldset style="margin:0; padding:10px; border:5px solid; min-height:100px"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x130 | legend 15,0 19.3x20 | div 15,30 570x20 | all 130'],
  ['a greatest height', '<fieldset style="margin:0; padding:10px; border:5px solid; max-height:30px"><legend style="padding:0">XX</legend><div style="height:80px"></div></fieldset>', 'fieldset 0,0 600x60 | legend 15,0 19.3x20 | div 15,30 570x80 | all 60'],
  ['less height than the legend', '<fieldset style="margin:0; padding:10px; border:5px solid; height:5px; box-sizing:border-box"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x45 | legend 15,0 19.3x20 | div 15,30 570x20 | all 45'],
  ['flex', '<fieldset style="margin:0; padding:10px; border:5px solid; display:flex"><legend style="padding:0; height:30px">XX</legend><i style="width:20px;height:10px"></i><i style="width:20px;height:10px"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x30 | i 15,40 20x10 | i 35,40 20x10 | all 65'],
  ['flex, column, centred', '<fieldset style="margin:0; padding:10px; border:5px solid; display:flex; flex-direction:column; align-items:center; height:100px"><legend style="padding:0">XX</legend><i style="width:20px;height:10px"></i><i style="width:20px;height:10px"></i></fieldset>', 'fieldset 0,0 600x130 | legend 15,0 19.3x20 | i 290,30 20x10 | i 290,40 20x10 | all 130'],
  ['grid', '<fieldset style="margin:0; padding:10px; border:5px solid; display:grid; grid-template-columns:50px 60px; gap:5px"><legend style="padding:0">XX</legend><i style="height:10px"></i><i style="height:10px"></i><i style="height:10px"></i></fieldset>', 'fieldset 0,0 600x70 | legend 15,0 19.3x20 | i 15,30 50x10 | i 70,30 60x10 | i 15,45 50x10 | all 70'],
  ['inline-flex', '<div>a<fieldset style="margin:0; padding:10px; border:5px solid; display:inline-flex"><legend style="padding:0">XX</legend><i style="width:20px;height:10px"></i></fieldset>b</div>', 'div 0,0 600x55 | fieldset 9.6,0 50x55 | legend 24.6,0 19.3x20 | i 24.6,30 20x10 | all 55'],
  ['inline-block', '<div>a<fieldset style="margin:0; padding:10px; border:5px solid; display:inline-block"><legend style="padding:0">XX</legend>one</fieldset>b</div>', 'div 0,0 600x65 | fieldset 9.6,0 58.9x65 | legend 24.6,0 19.3x20 | all 65'],
  ['inline', '<div>a<fieldset style="margin:0; padding:10px; border:5px solid; display:inline"><legend style="padding:0">XX</legend>one</fieldset>b</div>', 'div 0,0 600x65 | fieldset 9.6,0 58.9x65 | legend 24.6,0 19.3x20 | all 65'],
  ['table', '<fieldset style="margin:0; padding:10px; border:5px solid; display:table"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['table-cell', '<fieldset style="margin:0; padding:10px; border:5px solid; display:table-cell"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65', 'F: fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 69.5.'],
  ['contents', '<fieldset style="margin:0; padding:10px; border:5px solid; display:contents"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 0x0 | legend 0,0 600x20 | div 0,20 600x20 | all 40', 'S: fieldset 0,0 0x0 | legend 0,0 19.2x20 | div 0,20 600x20 | all 40.'],
  ['floated', '<div><fieldset style="margin:0; padding:10px; border:5px solid; float:left"><legend style="padding:0">XXXXXX</legend>one</fieldset></div>', 'div 0,0 600x0 | fieldset 0,0 87.8x65 | legend 15,0 57.8x20 | all 65'],
  ['floated, wider contents', '<div><fieldset style="margin:0; padding:10px; border:5px solid; float:left"><legend style="padding:0">XX</legend>one two three</fieldset></div>', 'div 0,0 600x0 | fieldset 0,0 155.2x65 | legend 15,0 19.3x20 | all 65'],
  ['a legend that is flex', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:flex"><i style="width:20px;height:10px"></i><i style="width:20px;height:10px"></i></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x55 | legend 15,0 40x10 | i 15,0 20x10 | i 35,0 20x10 | div 15,20 570x20 | all 55'],
  ['a legend that is inline', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:inline">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend that is a table', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:table">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['margins of the contents', '<fieldset style="margin:0; padding:10px; border:5px solid; padding:0"><legend style="padding:0">XX</legend><p style="margin:15px 0">a</p></fieldset>', 'fieldset 0,0 600x75 | legend 5,0 19.3x20 | p 5,35 590x20 | all 75'],
  ['margins of the contents, no legend', '<fieldset style="margin:0; padding:10px; border:5px solid; padding:0; border:0"><p style="margin:15px 0">a</p></fieldset>', 'fieldset 0,0 600x50 | p 0,15 600x20 | all 50'],
  ['an absolute box in it, from the bottom', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:absolute; bottom:0; right:0; width:5px; height:5px"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 590,55 5x5 | all 65'],
  ['an absolute box in it, from the top', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:absolute; top:0; left:0; width:5px; height:5px"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 5,20 5x5 | all 65'],
  ['an absolute box where it stands', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:absolute; width:5px; height:5px"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 15,50 5x5 | all 65'],
  ['its baseline', '<div style="display:flex; align-items:baseline"><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend>one</fieldset><b>x</b></div>', 'div 0,0 600x65 | fieldset 0,0 58.9x65 | legend 15,0 19.3x20 | b 58.9,30 9.6x20 | all 65'],
  ['its baseline, no contents', '<div style="display:flex; align-items:baseline"><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend></fieldset><b>x</b></div>', 'div 0,0 600x50 | fieldset 0,0 49.3x45 | legend 15,0 19.3x20 | b 49.3,30 9.6x20 | all 50'],
  ['hidden overflow', '<fieldset style="margin:0; padding:10px; border:5px solid; overflow:hidden; height:20px"><legend style="padding:0">XX</legend><div style="height:80px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,0 19.3x20 | div 15,30 570x80 | all 50'],
  ['it scrolls', '<fieldset style="margin:0; padding:10px; border:5px solid; overflow:scroll; height:60px"><legend style="padding:0">XX</legend><div style="height:80px"></div></fieldset>', 'fieldset 0,0 600x90 | legend 15,0 19.3x20 | div 15,30 570x80 | all 90', 'C: fieldset 0,0 600x90 | legend 15,0 19.3x20 | div 15,30 555x80 | all 90.'],
  ['beside a float', '<div><b style="float:left; width:50px; height:30px"></b><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset></div>', 'div 0,0 600x65 | b 0,0 50x30 | fieldset 50,0 550x65 | legend 65,0 19.3x20 | div 65,30 520x20 | all 65'],
  ['padding in percent', '<fieldset style="margin:0; padding:10px; border:5px solid; padding:10%"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x165 | legend 65,0 19.3x20 | div 65,80 470x20 | all 165'],
  ['::before', '<style>.q::before{content:"zz"; display:block; height:7px}</style><fieldset class=q style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'style 0,0 0x0 | fieldset 0,0 600x72 | legend 15,0 19.3x20 | div 15,37 570x20 | all 72'],
  ['::before that is a legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | div 15,15 570x20 | all 50'],
  ['an aspect ratio', '<fieldset style="margin:0; padding:10px; border:5px solid; width:100px; aspect-ratio:1"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 130x130 | legend 15,0 19.3x20 | div 15,30 100x20 | all 130', 'S: fieldset 0,0 130x145 | legend 15,0 19.2x20 | div 15,30 100x20 | all 145.'],
  ['a list item', '<fieldset style="margin:0; padding:10px; border:5px solid; display:list-item"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend with overflow', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; overflow:hidden; width:10px">XXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 10x20 | div 15,30 570x20 | all 65'],
  ['a fieldset in a legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0"><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">Y</legend>z</fieldset></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x110 | legend 15,0 39.6x65 | fieldset 15,0 39.6x65 | legend 30,0 9.6x20 | div 15,75 570x20 | all 110'],
  ['a legend as a div', '<div style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></div>', 'div 0,0 600x70 | legend 15,15 570x20 | div 15,35 570x20 | all 70', 'S: div 0,0 600x70 | legend 15,15 19.2x20 | div 15,35 570x20 | all 70.'],
  ['a floated legend in a flex container', '<fieldset style="margin:0; padding:10px; border:5px solid; display:flex"><legend style="padding:0; float:left">XX</legend><i style="width:20px;height:10px"></i></fieldset>', 'fieldset 0,0 600x50 | legend 15,15 19.3x20 | i 34.3,15 20x10 | all 50', 'S: fieldset 0,0 600x55 | legend 15,0 19.2x20 | i 15,30 20x10 | all 55.'],
  ['an automatic aspect ratio', '<fieldset style="margin:0; padding:10px; border:5px solid; width:100px; aspect-ratio:auto 1"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 130x130 | legend 15,0 19.3x20 | div 15,30 100x20 | all 130', 'S: fieldset 0,0 130x145 | legend 15,0 19.2x20 | div 15,30 100x20 | all 145.'],
  ['an aspect ratio, border-box', '<fieldset style="margin:0; padding:10px; border:5px solid; width:100px; aspect-ratio:1; box-sizing:border-box"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 100x100 | legend 15,0 19.3x20 | div 15,30 70x20 | all 100'],
  ['a legend half as high', '<fieldset style="margin:0; padding:10px; border:5px solid; height:100px"><legend style="padding:0; height:50%">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x130 | legend 15,0 19.3x50 | div 15,60 570x20 | all 130'],
  ['a legend that is a cell', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:table-cell">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend that is an inline block', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:inline-block; height:30px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x75 | legend 15,0 19.3x30 | div 15,40 570x20 | all 75'],
  ['a legend that is a grid', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:inline-grid; grid-template-columns:20px 30px"><i style="height:10px"></i><i style="height:10px"></i></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x55 | legend 15,0 50x10 | i 15,0 20x10 | i 35,0 30x10 | div 15,20 570x20 | all 55'],
  ['a legend with the display of its contents', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:contents">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x70 | legend 0,0 0x0 | div 15,35 570x20 | all 70'],
  ['a legend that is a list item', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; display:list-item">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a second legend on the line', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend>a<legend style="padding:0; display:inline-block">YYY</legend>b</fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | legend 24.6,30 28.9x20 | all 65', 'C: fieldset 0,0 600x105 | legend 15,0 19.3x20 | legend 15,50 570x20 | all 105. S: fieldset 0,0 600x105 | legend 15,0 19.2x20 | legend 15,50 28.8x20 | all 105.'],
  ['an item before all others', '<fieldset style="margin:0; padding:10px; border:5px solid; display:flex"><legend style="padding:0; order:3">XX</legend><i style="width:20px;height:10px"></i><b style="width:30px;height:10px; order:-1"></b></fieldset>', 'fieldset 0,0 600x55 | legend 15,0 19.3x20 | i 45,30 20x10 | b 15,30 30x10 | all 55'],
  ['a legend wider than its place, centred', '<fieldset style="margin:0; padding:10px; border:5px solid; width:60px; min-width:0"><legend style="padding:0; margin:0 auto">XXXXXXXXXXXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 90x65 | legend 15,0 125.2x20 | div 15,30 60x20 | all 65'],
  ['align=center, wider than its place', '<fieldset style="margin:0; padding:10px; border:5px solid; width:60px; min-width:0"><legend align=center style="padding:0">XXXXXXXXXXXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 90x65 | legend 15,0 125.2x20 | div 15,30 60x20 | all 65', 'S: fieldset 0,0 90x65 | legend -17.4,0 124.8x20 | div 15,30 60x20 | all 65.'],
  ['align=right, wider than its place', '<fieldset style="margin:0; padding:10px; border:5px solid; width:60px; min-width:0"><legend align=right style="padding:0">XXXXXXXXXXXXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 90x65 | legend 15,0 125.2x20 | div 15,30 60x20 | all 65', 'S: fieldset 0,0 90x65 | legend -49.8,0 124.8x20 | div 15,30 60x20 | all 65.'],
  ['align=center, margins', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=center style="padding:0; margin: 0 30px 0 10px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 280.4,0 19.3x20 | div 15,30 570x20 | all 65', 'C: fieldset 0,0 600x65 | legend 300.4,0 19.3x20 | div 15,30 570x20 | all 65. S: fieldset 0,0 600x65 | legend 290.4,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['align=right, margins', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=right style="padding:0; margin: 0 30px 0 10px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 535.7,0 19.3x20 | div 15,30 570x20 | all 65', 'C: fieldset 0,0 600x65 | legend 545.7,0 19.3x20 | div 15,30 570x20 | all 65. S: fieldset 0,0 600x65 | legend 565.8,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['align=right, an automatic right margin', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=right style="padding:0; margin-right: auto">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65', 'S: fieldset 0,0 600x65 | legend 565.8,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['align=justify', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=justify style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['align=CENTER', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=CENTER style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 290.4,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['align=center and justify-self', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=center style="padding:0; justify-self:right">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 290.4,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['align=center and text-align', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend align=center style="padding:0; text-align:right">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 290.4,0 19.3x20 | div 15,30 570x20 | all 65', 'C: fieldset 0,0 600x65 | legend 565.7,0 19.3x20 | div 15,30 570x20 | all 65. S: fieldset 0,0 600x65 | legend 565.8,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['padding in percent of the legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding: 0 10%">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 133.3x20 | div 15,30 570x20 | all 65', 'S: fieldset 0,0 600x65 | legend 15,0 114x20 | div 15,30 570x20 | all 65.'],
  ['a side margin in percent', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin-left:10%">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 72,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['all of the width', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="width:100%; padding:0 7px; box-sizing:border-box">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 570x20 | div 15,30 570x20 | all 65'],
  ['a greatest width of the legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; max-width:40px">XX XXXX XXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x105 | legend 15,0 40x60 | div 15,70 570x20 | all 105'],
  ['width of the least of its contents', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; width:min-content">XX XXXX XXX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x105 | legend 15,0 38.5x60 | div 15,70 570x20 | all 105'],
  ['width that fills', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; width:stretch; width:-webkit-fill-available; width:-moz-available">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 570x20 | div 15,30 570x20 | all 65'],
  ['a float in the contents', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><b style="float:left; width:20px; height:30px"></b>one</fieldset>', 'fieldset 0,0 600x75 | legend 15,0 19.3x20 | b 15,30 20x30 | all 75'],
  ['a float in the legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0"><b style="float:left; width:20px; height:30px"></b>one</legend>two</fieldset>', 'fieldset 0,0 600x75 | legend 15,0 48.9x30 | b 15,0 20x30 | all 75', 'S: fieldset 0,0 600x65 | legend 15,0 48.8x20 | b 15,0 20x30 | all 65.'],
  ['margins in the legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0"><p style="margin:7px 3px">XX</p></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x79 | legend 15,0 25.3x34 | p 18,7 19.3x20 | div 15,44 570x20 | all 79', 'S: fieldset 0,0 600x65 | legend 15,0 25.2x20 | p 18,0 19.2x20 | div 15,30 570x20 | all 65.'],
  ['a sticky legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; position:sticky; top:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['as wide as its contents', '<fieldset style="margin:0; padding:10px; border:5px solid; width:max-content"><legend style="padding:0">XX XXXX</legend>one</fieldset>', 'fieldset 0,0 97.4x65 | legend 15,0 67.4x20 | all 65'],
  ['the least of its contents', '<fieldset style="margin:0; padding:10px; border:5px solid; width:min-content"><legend style="padding:0">XX XXXX</legend>one</fieldset>', 'fieldset 0,0 68.5x85 | legend 15,0 38.5x40 | all 85'],
  ['a flex item', '<div style="display:flex; width:200px"><fieldset style="margin:0; padding:10px; border:5px solid; flex:1"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset><fieldset style="margin:0; padding:10px; border:5px solid; flex:1; height:80px"><legend style="padding:0">Y</legend><div style="height:20px"></div></fieldset></div>', 'div 0,0 200x110 | fieldset 0,0 100x110 | legend 15,0 19.3x20 | div 15,30 70x20 | fieldset 100,0 100x110 | legend 115,0 9.6x20 | div 115,30 70x20 | all 110'],
  ['a stretched item with half as high a box', '<div style="display:flex; height:120px"><fieldset style="margin:0; padding:10px; border:5px solid; width:50px"><legend style="padding:0">XX</legend><div style="height:50%"></div></fieldset></div>', 'div 0,0 600x120 | fieldset 0,0 80x120 | legend 15,0 19.3x20 | div 15,30 50x37.5 | all 120'],
  ['in a grid', '<div style="display:grid; grid-template-columns:100px 100px; grid-template-rows:90px"><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset><fieldset style="margin:0; padding:10px; border:5px solid; align-self:end"><legend style="padding:0">Y</legend><div style="height:20px"></div></fieldset></div>', 'div 0,0 600x90 | fieldset 0,0 100x90 | legend 15,0 19.3x20 | div 15,30 70x20 | fieldset 100,25 100x65 | legend 115,25 9.6x20 | div 115,55 70x20 | all 90'],
  ['contents in the middle', '<fieldset style="margin:0; padding:10px; border:5px solid; height:100px; align-content:center"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x130 | legend 15,0 19.3x20 | div 15,62.5 570x20 | all 130', 'S: fieldset 0,0 600x130 | legend 15,32.5 19.2x20 | div 15,62.5 570x20 | all 130.'],
  ['margin-trim and first margin', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><p style="margin:15px 0">a</p></fieldset>', 'fieldset 0,0 600x95 | legend 15,0 19.3x20 | p 15,45 570x20 | all 95'],
  ['an inline fieldset in a text', '<div>a <fieldset style="margin:0; padding:10px; border:5px solid; display:inline-block; vertical-align:top"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset> b</div>', 'div 0,0 600x65 | fieldset 19.3,0 49.3x65 | legend 34.3,0 19.3x20 | div 34.3,30 19.3x20 | all 65'],
  ['a rtl legend', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend dir=rtl style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a legend of size containment', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; contain:size; width:30px; height:12px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x57 | legend 15,0 30x12 | div 15,22 570x20 | all 57'],
  ['a fieldset of size containment', '<fieldset style="margin:0; padding:10px; border:5px solid; contain:size"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x30 | legend 15,0 19.3x20 | div 15,30 570x20 | all 30'],
  ['a table in it', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><table style="border-spacing:0"><tr><td style="padding:0">a</td></tr></table></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | table 15,30 9.6x20 | tbody 15,30 9.6x20 | tr 15,30 9.6x20 | td 15,30 9.6x20 | all 65'],
  ['a fixed box where it stands', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:fixed; width:5px; height:5px"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 15,50 5x5 | all 65'],
  ['an absolute box in the legend', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0">XX<i style="position:absolute; top:0; left:0; width:5px; height:5px"></i></legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | i 5,20 5x5 | div 15,30 570x20 | all 65', 'C: fieldset 0,0 600x65 | legend 15,0 19.3x20 | i 5,5 5x5 | div 15,30 570x20 | all 65.'],
  ['an absolute box half as high', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:absolute; top:50%; left:0; width:50%; height:50%"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 5,40 295x20 | all 65'],
  ['an absolute box in a grid', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative; display:grid"><legend style="padding:0">XX</legend><div style="height:20px"></div><i style="position:absolute; width:5px; height:5px; align-self:end; justify-self:end"></i></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | i 590,55 5x5 | all 65'],
  ['an absolute box in a flex container', '<fieldset style="margin:0; padding:10px; border:5px solid; position:relative; display:flex; align-items:flex-end; height:60px"><legend style="padding:0">XX</legend><i style="position:absolute; width:5px; height:5px"></i></fieldset>', 'fieldset 0,0 600x90 | legend 15,0 19.3x20 | i 15,70 5x5 | all 90'],
  ['a column from its end', '<fieldset style="margin:0; padding:10px; border:5px solid; display:flex; flex-direction:column-reverse; height:60px"><legend style="padding:0">XX</legend><i style="width:20px; height:10px"></i></fieldset>', 'fieldset 0,0 600x90 | legend 15,0 19.3x20 | i 15,65 20x10 | all 90', 'S: fieldset 0,0 600x90 | legend 15,0 570x20 | i 15,65 20x10 | all 90.'],
  ['a box that fills', '<fieldset style="margin:0; padding:10px; border:5px solid; display:grid; height:60px"><legend style="padding:0">XX</legend><i></i></fieldset>', 'fieldset 0,0 600x90 | legend 15,0 19.3x20 | i 15,30 570x45 | all 90'],
  ['a summary', '<details open><summary style="list-style:none">s</summary><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset></details>', 'details 0,0 600x85 | summary 0,0 600x20 | fieldset 0,20 600x65 | legend 15,20 19.3x20 | div 15,50 570x20 | all 85'],
  ['a legend with a border of its own box', '<fieldset style="margin:0; padding:10px; border:5px solid; border-style:none"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x60 | legend 10,0 19.3x20 | div 10,30 580x20 | all 60'],
  ['a least width', '<div style="width:20px"><fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0">XXXX XX</legend><div style="height:20px"></div></fieldset></div>', 'div 0,0 20x85 | fieldset 0,0 68.5x85 | legend 15,0 38.5x40 | div 15,50 38.5x20 | all 85'],
  ['a fieldset that is a list item', '<fieldset style="margin:0; padding:10px; border:5px solid; display:list-item"><legend style="padding:0">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65'],
  ['a list item with nothing in it', '<fieldset style="margin:0; padding:10px; border:5px solid; display:list-item"></fieldset>', 'fieldset 0,0 600x30 | all 30'],
  ['a list item as wide as its text', '<fieldset style="margin:0; padding:10px; border:5px solid; display:list-item; list-style-position:inside; width:max-content">XX</fieldset>', 'fieldset 0,0 49.3x50 | all 50'],
  ['an upper margin that reaches below the middle of a high border', '<fieldset style="margin:0; padding:10px; border:5px solid; border-top-width:40px"><legend style="padding:0; margin-top:15px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | legend 15,15 19.3x20 | div 15,50 570x20 | all 85', 'C: legend 15,10. S: fieldset 0,15 600x85 | legend 15,25 19.2x20 | div 15,65 570x20 | all 100.'],
  ['a lower margin that a high border has no room for under the middle', '<fieldset style="margin:0; padding:10px; border:5px solid; border-top-width:40px"><legend style="padding:0; margin-bottom:15px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x85 | legend 15,5 19.3x20 | div 15,50 570x20 | all 85', 'C, S: fieldset 0,0 600x90 | legend 15,10 19.3x20 | div 15,55 570x20 | all 90.'],
  ['a negative margin under it', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin-bottom:-20px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,0 19.3x20 | div 15,15 570x20 | all 50'],
  ['a negative margin above it', '<fieldset style="margin:0; padding:10px; border:5px solid"><legend style="padding:0; margin-top:-18px">XX</legend><div style="height:20px"></div></fieldset>', 'fieldset 0,0 600x50 | legend 15,-15 19.3x20 | div 15,15 570x20 | all 50', 'C, S: fieldset 0,0 600x65 | legend 15,0 19.3x20 | div 15,30 570x20 | all 65.'],
];

// What `clientLeft`, `clientTop`, `clientWidth`, `clientHeight`, `scrollWidth` and `scrollHeight` say. The client area is within the border as it is drawn, but for a fieldset that scrolls or
// clips: there it begins below the legend, as in Firefox and Safari. (Chrome has it begin at the border too, and the scroll height is that of the contents alone. Safari has every
// fieldset's client area begin below its legend.)
globalThis.legendSizes = [
  ['a legend', '', '5 5 590 55 590 55'],
  ['a higher border', 'border-top-width: 40px', '5 40 590 40 590 40'],
  ['less height than the contents', 'height: 20px', '5 5 590 40 590 45'],
  ['it clips', 'height: 20px; overflow: hidden', '5 20 590 25 590 40'],
  ['it scrolls', 'height: 20px; overflow: auto', '5 20 590 25 590 40'],
  ['a higher border, and it scrolls', 'border-top-width: 40px; height: 20px; overflow: auto', '5 40 590 40 590 40'],
  ['it is scrolled up', 'height: 20px; overflow: auto; display: flex; flex-direction: column-reverse', '5 20 590 25 590 25'],
  ['no legend', '', '5 5 590 40 590 40', '', (f) => f.firstElementChild.remove()],
];

// What getComputedStyle() says of the fieldset's width, height, top padding and top border, and of the legend's width, height and side margins. The height of a fieldset has the legend's
// room in it, as in Chrome and Firefox: `height: 100px` is 100px (85px in Safari). An automatic margin is what the layout made of it, as in Firefox and Safari (0 in Chrome).
globalThis.legendValues = [
  ['plain', '', '', '570px 35px 10px 5px 19.3px 20px 0px 0px'],
  ['a height', 'height: 100px', '', '570px 100px 10px 5px 19.3px 20px 0px 0px'],
  ['a height, border-box', 'height: 100px; box-sizing: border-box', '', '600px 100px 10px 5px 19.3px 20px 0px 0px'],
  ['a higher border', 'border-top-width: 40px', '', '570px 20px 10px 40px 19.3px 20px 0px 0px'],
  ['padding in percent', 'padding: 5%', '', '530px 35px 30px 5px 19.3px 20px 0px 0px'],
  ['automatic margins', '', 'margin: 0 auto', '570px 35px 10px 5px 19.3px 20px 275.4px 275.4px'],
  ['an automatic left margin', '', 'margin-left: auto', '570px 35px 10px 5px 19.3px 20px 550.7px 0px'],
];

globalThis.legends = () => {
  const numbers = (s) => (s.match(/-?\d+(\.\d+)?/g) ?? []).map(Number), said = (s) => s.replace(/-?\d+(\.\d+)?/g, '#');
  const same = (a, b) => { const x = numbers(a), y = numbers(b); return said(a) === said(b) && x.every((v, i) => Math.abs(v - y[i]) < 0.15); };
  let wrong = '';
  for (const [name, html, answer] of legendRows) { const found = boxesOf(html); if (!same(found, answer)) wrong += `${name}: ${found} (and not ${answer})\n`; }
  for (const [name, style, answer, , change] of legendSizes) {
    boxesOf(`<fieldset style="margin: 0; padding: 10px; border: 5px solid; ${style}"><legend style="padding: 0">XX</legend><div style="height: 20px"></div></fieldset>`);
    const f = document.querySelector('#place fieldset'); change?.(f);
    const found = [f.clientLeft, f.clientTop, f.clientWidth, f.clientHeight, f.scrollWidth, f.scrollHeight].join(' ');
    if (found !== answer) wrong += `${name}: ${found} (and not ${answer})\n`;
  }
  for (const [name, style, its, answer] of legendValues) {
    boxesOf(`<fieldset style="margin: 0; padding: 10px; border: 5px solid; ${style}"><legend style="padding: 0; ${its}">XX</legend><div style="height: 20px"></div></fieldset>`);
    const s = getComputedStyle(document.querySelector('#place fieldset')), l = getComputedStyle(document.querySelector('#place legend'));
    const found = [s.width, s.height, s.paddingTop, s.borderTopWidth, l.width, l.height, l.marginLeft, l.marginRight].join(' ');
    if (!same(found, answer)) wrong += `${name}: ${found} (and not ${answer})\n`;
  }
  return wrong || 'ok';
};

// Each change leaves the page as one that was made so from the start.
globalThis.legendSteps = () => {
  let wrong = '';
  const plain = '<fieldset style="margin: 0; padding: 10px; border: 5px solid">one <b>two</b><legend style="padding: 0">XX</legend><div style="height: 20px"></div><legend style="padding: 0">YYYY</legend></fieldset><p style="margin: 0">after</p>';
  const now = () => { const at = document.getElementById('place'), o = at.getBoundingClientRect(); return [...at.querySelectorAll('*')].map((e) => { const r = e.getBoundingClientRect(); return `${e.localName} ${[r.left - o.left, r.top - o.top, r.width, r.height].map((v) => Math.round(v * 10) / 10).join(' ')}`; }).join(' | ') + ` | ${o.height}`; };
  boxesOf(plain);
  const at = document.getElementById('place'), $ = (s) => at.querySelector(s), first = $('legend'), field = $('fieldset');
  const steps = {
    'a longer text': () => { first.textContent = 'XXXXXX XX'; },
    'a height': () => { first.style.height = '37px'; },
    'it floats': () => { first.style.float = 'left'; },
    'it does not': () => { first.style.float = ''; first.style.height = ''; },
    'it is positioned': () => { first.style.position = 'absolute'; },
    'and relative': () => { first.style.position = 'relative'; first.style.top = '3px'; },
    'it goes': () => { first.remove(); },
    'it comes back behind the other one': () => { field.append(first); },
    'and before it': () => { field.prepend(first); },
    'not displayed': () => { first.style.display = 'none'; },
    'displayed as a flex container': () => { first.style.display = 'flex'; },
    'a higher border': () => { field.style.borderTopWidth = '50px'; },
    'no border': () => { field.style.border = '0'; },
    'a flex container': () => { field.style.display = 'flex'; },
    'a text in it': () => { field.append('last'); },
    'a height of the fieldset': () => { field.style.height = '120px'; },
    'a grid': () => { field.style.display = 'grid'; },
    'inline': () => { field.style.display = 'inline'; },
    'a block with neither': () => { field.style.display = ''; field.style.height = ''; $('legend:not(:first-child)').remove(); first.remove(); },
    'a legend in a box without one': () => { const d = document.createElement('div'); d.style.display = 'contents'; d.append(first); field.append(d); },
    'the first element of the page behind it goes': () => { $('p').remove(); },
    'align': () => { first.align = 'right'; },
    'a wider place': () => { at.style.width = '700px'; },
    'and as before': () => { at.style.width = '600px'; first.align = ''; },
  };
  for (const [name, step] of Object.entries(steps)) {
    step(); const found = now(), html = at.innerHTML, width = at.style.width;
    const copy = at.cloneNode(true); at.replaceWith(copy); const fresh = now(); copy.replaceWith(at); now();
    if (found !== fresh) wrong += `${name}: ${found} (and a new one ${fresh})\n`;
  }
  return wrong || 'ok';
};

// What is at some points of the first row's fieldset: the legend, not the border that it stands on, and beside it the fieldset.
globalThis.legendPoints = () => {
  boxesOf(legendRows[0][1]);
  const o = document.querySelector('#place fieldset').getBoundingClientRect();
  return [[2, 12], [20, 1], [20, 18], [50, 12], [100, 22], [300, 35]].map(([x, y]) => document.elementFromPoint(o.left + x, o.top + y).localName).join(' ');
};

// A legend is on the border of its fieldset, which neither scrolls it nor clips it: where it, and what is scrolled, are, and what is at some points. (Safari scrolls it with the contents,
// and has it where it was all the same when it is asked what is there.)
globalThis.legendScrolls = () => {
  boxesOf('<fieldset style="margin: 0; padding: 10px; border: 5px solid; overflow: auto; height: 20px"><legend style="padding: 0">XX</legend><div style="height: 80px">c</div></fieldset>');
  const f = document.querySelector('#place fieldset'), [l, d] = f.children, o = f.getBoundingClientRect(), out = [];
  for (const to of [0, 17, 1000]) {
    f.scrollTop = to;
    out.push([f.scrollTop, ...[l, d].map((e) => { const r = e.getBoundingClientRect(); return `${r.left - o.left},${r.top - o.top}`; }),
      ...[[20, 5], [100, 10], [20, 24], [100, 24], [100, 44], [100, 49]].map(([x, y]) => document.elementFromPoint(o.left + x, o.top + y).localName)].join(' '));
  }
  // It is no wider to scroll for a long legend, all of which is seen.
  boxesOf('<fieldset style="margin: 0; padding: 10px; border: 5px solid; overflow: hidden; height: 20px; width: 100px; min-width: 0"><legend style="padding: 0; white-space: nowrap">XXXXXXXXXXXXXXXXXXXXXXXXX</legend><div style="height: 30px">c</div></fieldset>');
  const g = document.querySelector('#place fieldset'), at = g.getBoundingClientRect();
  out.push([g.scrollWidth, g.clientWidth, document.elementFromPoint(at.left + 170, at.top + 5).localName].join(' '));
  return out.join('\n');
};

// What a ResizeObserver says: the height has the legend's room in it, and the contents are said to begin at the padding.
globalThis.legendObserved = async () => {
  boxesOf(legendRows[0][1]);
  const f = document.querySelector('#place fieldset');
  const [entry] = await new Promise((done) => new ResizeObserver(done).observe(f));
  const r = entry.contentRect;
  return [r.left, r.top, r.width, r.height, entry.contentBoxSize[0].blockSize, entry.borderBoxSize[0].blockSize].join(' ');
};

// The text of a page has the legend where the document has it.
globalThis.legendTexts = () => {
  const said = [];
  for (const inner of ['<legend>XX</legend><p style="margin: 0">one</p>', 'one<legend>two</legend>three']) { boxesOf(`<fieldset>${inner}</fieldset>`); said.push(document.querySelector('#place fieldset').innerText); }
  return JSON.stringify(said);
};

// The `display` of a legend is what the page says, whatever its box is ("This does not change the computed value", HTML 15.3.12), and that of the rendered one is a block:
// so its text is a line of its own. (Firefox 162 has these displays, and the text of a rendered legend that says `inline` on the line of what is behind it. In Chrome 160 and
// Safari 27.3 every legend is a block, where no fieldset is too: GitHub #1630.)
globalThis.legendDisplays = () => {
  const place = document.getElementById('place') ?? document.body.appendChild(Object.assign(document.createElement('div'), { id: 'place' })), said = [];
  const row = (name, html) => { place.innerHTML = html; const l = place.querySelector('.l'); said.push(`${name}: ${getComputedStyle(l).display} ${JSON.stringify(place.innerText)}`); };
  for (const d of ['inline', 'inline-block', 'inline-flex', 'inline-grid', 'inline-table', 'table-cell', 'table-row', 'ruby', 'flex', 'list-item', 'contents', 'none']) row(d, `<fieldset><legend class=l style="display:${d}">one</legend>two</fieldset>`);
  row('the second', '<fieldset><legend>zero</legend>a<legend class=l style="display:inline">one</legend>two</fieldset>');
  row('the second, behind one that floats', '<fieldset><legend style="float:left">zero</legend>a<legend class=l style="display:inline">one</legend>two</fieldset>');
  row('behind a text', '<fieldset>a<legend class=l style="display:inline">one</legend>two</fieldset>');
  row('it floats', '<fieldset>a<legend class=l style="display:inline; float:left">one</legend>two</fieldset>');
  row('in a div', '<div>a<legend class=l style="display:inline">one</legend>two</div>');
  const l = place.querySelector('.l'), wide = l.offsetWidth < 100 && l.offsetLeft > place.firstChild.offsetLeft ? 'on the line' : 'a block';
  place.innerHTML = '';
  return [...said, wide].join('\n');
};
