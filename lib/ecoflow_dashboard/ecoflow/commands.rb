# frozen_string_literal: true

module EcoflowDashboard
  module Ecoflow
    # Setting commands for Client#set_quota. Which station takes which command is told by what the
    # station reports (see UsbControl), not by its model name.
    module Commands
      # The key a station reports when it has the USB/DC button that #usb switches
      USB_STATE_KEY = 'pd.dcOutState'

      module_function

      # The USB/DC button: USB ports on or off
      def usb(enabled) = { moduleType: 1, operateType: 'dcOutCfg', params: { enabled: enabled ? 1 : 0 } }
    end
  end
end
