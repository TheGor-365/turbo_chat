// Entry point for the build script in your package.json
import { Turbo } from "@hotwired/turbo-rails"
import { requestConfirmation } from "./lib/confirmation_dialog"

// All declarative Turbo confirmations use the same fail-closed UI.
Turbo.config.forms.confirm = message => requestConfirmation({message})
import "./controllers"
import * as bootstrap from "bootstrap"
import "./channels"
