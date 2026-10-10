module server

import modules.analysis { Project }
import modules.lsp { PositionParams }
import modules.rpc { Fault }
import modules.vfs { FileId }

struct ProjectPosition {
	project &Project
	file    FileId
	offset  int
}

fn (mut s Session) project_position(params PositionParams) !ProjectPosition {
	position := params.position.position() or {
		return Fault{.invalid_params, err.msg()}
	}
	view := s.documents.view(params.text_document.uri)!
	offset := view.text.offset(position, s.documents.encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
	project := s.documents.project(view)!
	return ProjectPosition{project, view.id, offset}
}
