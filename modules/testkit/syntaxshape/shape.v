module syntaxshape

import modules.syntax { Kind, Tree }

pub struct Shape {
pub:
	kinds []Kind
	texts map[Kind][]string
}

pub fn Shape.new(tree &Tree, text_kinds []Kind) Shape {
	mut kinds := []Kind{}
	mut texts := map[Kind][]string{}
	mut walk := tree.walk()
	for element in walk {
		if element.kind in [.root, .token] {
			continue
		}
		kinds << element.kind
		if element.kind !in text_kinds {
			continue
		}
		texts[element.kind] << element.text().trim_space()
	}
	return Shape{kinds, texts}
}
