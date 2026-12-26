import { Action, ActionPanel, Form, useNavigation } from "@raycast/api";

interface Props {
  ssid?: string;
  onConnect: (ssid: string, password?: string) => Promise<boolean>;
}

export function ConnectForm({ ssid, onConnect }: Props) {
  const { pop } = useNavigation();

  async function submit(values: { ssid?: string; password: string }) {
    const name = ssid ?? values.ssid;
    if (name && (await onConnect(name, values.password || undefined))) pop();
  }

  return (
    <Form
      navigationTitle={ssid ? `Connect to ${ssid}` : "Join Other Network"}
      actions={
        <ActionPanel>
          <Action.SubmitForm title="Connect" onSubmit={submit} />
        </ActionPanel>
      }
    >
      {ssid ? (
        <Form.Description title="Network" text={ssid} />
      ) : (
        <Form.TextField id="ssid" title="Network Name" placeholder="Exact name of the network" />
      )}
      <Form.PasswordField id="password" title="Password" placeholder={ssid ? "" : "Leave empty for open networks"} />
    </Form>
  );
}
