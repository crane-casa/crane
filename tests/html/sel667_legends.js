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
];

globalThis.legends = () => {
  const numbers = (s) => (s.match(/-?\d+(\.\d+)?/g) ?? []).map(Number), said = (s) => s.replace(/-?\d+(\.\d+)?/g, '#');
  const same = (a, b) => { const x = numbers(a), y = numbers(b); return said(a) === said(b) && x.every((v, i) => Math.abs(v - y[i]) < 0.15); };
  let wrong = '';
  for (const [name, html, answer] of legendRows) { const found = boxesOf(html); if (!same(found, answer)) wrong += `${name}: ${found} (and not ${answer})\n`; }
  for (const [name, style, answer] of legendSizes) {
    boxesOf(`<fieldset style="margin: 0; padding: 10px; border: 5px solid; ${style}"><legend style="padding: 0">XX</legend><div style="height: 20px"></div></fieldset>`);
    const f = document.querySelector('#place fieldset'), found = [f.clientLeft, f.clientTop, f.clientWidth, f.clientHeight, f.scrollWidth, f.scrollHeight].join(' ');
    if (found !== answer) wrong += `${name}: ${found} (and not ${answer})\n`;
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
